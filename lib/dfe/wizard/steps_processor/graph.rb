require_relative 'graph/dsl'
require_relative 'graph/registry'
require_relative 'graph/navigation_resolver'

module DfE
  module Wizard
    module StepsProcessor
      # Graph-based steps processor for multi-step wizards.
      #
      # Supports linear, conditional, and custom branching with explicit
      # node/edge definitions. Separates concerns into three focused classes:
      #
      # 1. **Graph** - Public interface (root_step, next_step, previous_step,
      #                path_traversal, find_step, step_definitions, metadata)
      # 2. **Registry** - Data storage (nodes, edges, callbacks)
      # 3. **NavigationResolver** - Navigation logic (predicate evaluation, edge traversal)
      #
      # Use Graph for multi-path workflows where step order isn't linear.
      #
      # @example Simple linear graph
      #   Graph.draw(wizard, predicate_caller: state_store) do |g|
      #     g.add_node :step1, Step1
      #     g.add_node :step2, Step2
      #     g.root :step1
      #     g.add_edge from: :step1, to: :step2
      #   end
      #
      # @example With conditional branching
      #   Graph.draw(wizard, predicate_caller: state_store) do |g|
      #     g.add_node :visa_type, VisaTypeStep
      #     g.add_node :student, StudentDetailsStep
      #     g.add_node :work, WorkDetailsStep
      #
      #     g.root :visa_type
      #     g.add_conditional_edge from: :visa_type, when: :student_visa?, then: :student, else: :work
      #   end
      class Graph < Base
        # Builds a wizard graph, yielding the DSL so the caller can add nodes/edges.
        #
        # @param wizard [Object] The wizard instance
        # @param predicate_caller [Object] Object to call predicate methods on.
        #   Typically the state_store, so predicates like `:needs_permission?` are called
        #   on the state store directly, keeping predicate logic in the state store.
        # @yieldparam dsl [DSL] The graph DSL builder
        # @return [Graph]
        #
        # @raise [ArgumentError] If no block given
        # @raise [ArgumentError] If root node not set
        # @raise [ArgumentError] If the graph declares journeys and the wizard
        #   was built without one of them
        #
        # @example
        #   Graph.draw(wizard, predicate_caller: state_store) do |g|
        #     g.add_node :nationality, NationalityStep
        #     g.add_conditional_edge from: :nationality, when: :needs_visa?, then: :visa, else: :review
        #   end
        def self.draw(wizard, predicate_caller:)
          raise ArgumentError, 'A block must be given to Graph.draw' unless block_given?

          graph = new(wizard, predicate_caller:)
          dsl = DSL.new(graph.registry, wizard, predicate_caller:)
          yield(dsl)
          check_journey(graph.registry, wizard)

          unless graph.root_step
            raise ArgumentError, 'Graph must have a root node set. Call g.root(:some_step)'
          end

          add_review_navigation(dsl, graph.registry, wizard)
          graph
        end

        # A graph with journeys draws only the wizard's, so a wizard built
        # without one of them would have no ending
        def self.check_journey(registry, wizard)
          return if registry.journeys.empty?

          journey = wizard.journey&.to_sym if wizard.respond_to?(:journey)
          return if registry.journeys.include?(journey)

          declared = registry.journeys.map(&:inspect).join(', ')
          raise ArgumentError, "Build the wizard with journey: one of #{declared} (got #{journey.inspect})"
        end
        private_class_method :check_journey

        # With review navigation on, the review callbacks go after the
        # wizard's own, so the wizard's win when they return a step
        def self.add_review_navigation(dsl, registry, wizard)
          return unless wizard.respond_to?(:review_navigation?, true) && wizard.send(:review_navigation?)
          raise ArgumentError, 'review_navigation? needs graph.check_answers' unless registry.check_answers_node

          dsl.before_next_step { wizard.next_step_in_review if wizard.return_to_review? }
          dsl.before_previous_step { wizard.previous_step_in_review(wizard.return_to_review) }
        end
        private_class_method :add_review_navigation

        attr_reader :registry, :resolver

        # @param wizard [Object] The wizard instance
        # @param predicate_caller [Object] Object to call predicate methods on
        # @api public
        def initialize(wizard, predicate_caller:)
          @wizard = wizard
          @predicate_caller = predicate_caller
          @registry = Registry.new
          @resolver = NavigationResolver.new(registry: @registry, wizard:, predicate_caller:)
        end

        # Return the root (starting) step for this graph.
        #
        # Root can be:
        # - **Fixed**: Set once at build time with `g.root(:step_id)`
        # - **Dynamic**: Evaluated at runtime with `g.conditional_root { |state| ... }`
        #
        # @return [Symbol] Root step ID
        # @raise [ArgumentError] If no root defined
        #
        # @example Fixed root
        #   Graph.draw(wizard, predicate_caller: state_store) do |g|
        #     g.add_node :start, StartStep
        #     g.root :start  # Always :start
        #   end
        #   graph.root_step  # => :start
        #
        # @example Dynamic root
        #   Graph.draw(wizard, predicate_caller: state_store) do |g|
        #     g.add_node :simple_path, SimpleStep
        #     g.add_node :complex_path, ComplexStep
        #     g.conditional_root { |state| state.is_complex? ? :complex_path : :simple_path }
        #   end
        #   graph.root_step  # => :simple_path or :complex_path depending on state
        def root_step
          return @registry.root_node if @registry.root_node

          if @registry.conditional_root_block
            @registry.conditional_root_block.call(@predicate_caller)
          elsif @registry.conditional_root_method
            @wizard.method(@registry.conditional_root_method).call
          end
        end

        # Navigate to next step from current step.
        #
        # Evaluates edges in order:
        # 1. Calls before_next callbacks (can override navigation)
        # 2. Checks custom branching edges
        # 3. Checks multiple conditional edges (N-way branching)
        # 4. Checks conditional edges (if/else)
        # 5. Checks simple edges (linear)
        #
        # @param step [Symbol, nil] Current step (defaults to wizard's current)
        # @return [Symbol, nil] Next step ID or nil if no valid transition
        #
        # @example Basic navigation
        #   graph.next_step(:step1)  # => :step2
        #   graph.next_step(:final)  # => nil (no outgoing edge)
        #
        # @example With conditional
        #   graph.next_step(:visa_check)  # => :student (if eligible) or :worker (if not)
        def next_step(step = nil)
          @resolver.next_step(step)
        end

        # Navigate to previous step.
        #
        # Reverses path traversal to find the previous step in the wizard history.
        # Calls before_previous callbacks before evaluating.
        #
        # @param step [Symbol, nil] Current step (defaults to wizard's current)
        # @return [Symbol, nil] Previous step ID or nil if at root
        #
        # @example Basic navigation
        #   graph.previous_step(:step2)  # => :step1
        #   graph.previous_step(:step1)  # => nil (already at root)
        #
        # @example Prevent going back
        #   Graph.draw(wizard, predicate_caller: state_store) do |g|
        #     g.before_previous_step { return nil if payment_locked? }
        #   end
        def previous_step(step = nil)
          @resolver.previous_step(step)
        end

        # Calculate the path from root (or from a given step) to a target step.
        #
        # Uses graph traversal (BFS) to find all steps between the start and
        # target, respecting all edge types and their conditions.
        #
        # Returns empty array if target is unreachable from the start, or the
        # start is not a node.
        #
        # @param target_step [Symbol, nil] Target step (defaults to wizard's current)
        # @param from [Symbol, nil] Step to start from (defaults to the root)
        # @return [Array<Symbol>] Path from start to target, both included (empty if unreachable)
        #
        # @example Linear path
        #   graph.path_traversal(:step3)  # => [:step1, :step2, :step3]
        #
        # @example With branching
        #   graph.path_traversal(:student)  # => [:visa_type, :student]
        #   graph.path_traversal(:worker)   # => [:visa_type, :worker]
        #
        # @example Unreachable step
        #   graph.path_traversal(:orphaned)  # => []
        #
        # @example From a given step
        #   graph.path_traversal(:review, from: :student)  # => [:student, :review]
        def path_traversal(target_step = nil, from: nil)
          @resolver.path_traversal(target_step, from:)
        end

        # Find step class by node ID.
        #
        # Returns the step class associated with a node. Used by wizard to
        # instantiate step objects during navigation.
        #
        # Returns nil (never raises) for missing nodes.
        #
        # @param node_id [Symbol] Node identifier
        # @return [Class, nil] The step class or nil if not found
        #
        # @example Existing node
        #   graph.find_step(:personal_info)  # => Steps::PersonalInfoStep
        #
        # @example Missing node
        #   graph.find_step(:missing)  # => nil
        def find_step(node_id)
          @registry.nodes[node_id]&.klass
        end

        # Get all step definitions as a hash.
        #
        # Returns mapping of all node IDs to their step classes.
        # Used for instantiation, validation, and documentation.
        #
        # @return [Hash{Symbol => Class}] { node_id => step_class }
        #
        # @example
        #   graph.step_definitions
        #   # => {
        #   #   personal_info: Steps::PersonalInfoStep,
        #   #   contact: Steps::ContactStep,
        #   #   confirmation: Steps::ConfirmationStep
        #   # }
        def step_definitions
          @registry.nodes.transform_values(&:klass)
        end

        # The check answers node, declared with `g.check_answers`.
        #
        # @return [Symbol, nil] Node ID, or nil if the graph declares none
        #
        # @example
        #   Graph.draw(wizard, predicate_caller: state_store) do |g|
        #     g.check_answers :check_answers, CheckAnswersStep
        #   end
        #   graph.check_answers_step  # => :check_answers
        def check_answers_step
          @registry.check_answers_node
        end

        # Generate comprehensive metadata for documentation and visualization.
        #
        # Produces rich hash suitable for:
        # - Markdown documentation generation
        # - Mermaid state/flowchart diagrams
        # - GraphViz DOT visualization
        # - JSON serialization for external tools
        #
        # @return [Hash] Metadata structure with:
        #   - structure_type: :graph
        #   - root_step: Symbol
        #   - check_answers_step: Symbol (only when the graph declares one)
        #   - journeys: [Symbol] and journey: Symbol (only when the graph
        #     declares journeys: all of them, and the one drawn, whose steps
        #     and transitions these are)
        #   - steps: { id => { class:, label: } }
        #   - edges: [ { from:, to:, type:, label: } ]
        #   - branch_metadata: { from => { branches: [...], default: } }
        #   - counts: { steps:, edges:, conditional_edges:, etc. }
        #
        # @example
        #   metadata = graph.metadata
        #   # {
        #   #   structure_type: :graph,
        #   #   root_step: :visa_type,
        #   #   steps: {
        #   #     visa_type: { class: VisaTypeStep, label: "Visa Type" },
        #   #     student: { class: StudentStep, label: "Student Details" },
        #   #     worker: { class: WorkerStep, label: "Work Details" }
        #   #   },
        #   #   edges: [
        #   #     { from: :visa_type, to: :student, type: :conditional, label: "Student?" }
        #   #   ],
        #   #   counts: {
        #   #     steps: 3,
        #   #     edges: 1,
        #   #     simple_edges: 0,
        #   #     conditional_edges: 1,
        #   #     multiple_conditional_edges: 0,
        #   #     custom_branching_edges: 0
        #   #   }
        #   # }
        def metadata
          {
            structure_type: :graph,
            root_step: build_root_step,
            check_answers_step: check_answers_step,
            **journeys_metadata,
            steps: build_steps_metadata,
            transitions: build_all_transitions_metadata,
            counts: build_counts_metadata,
          }.tap { |metadata| metadata.delete(:check_answers_step) unless check_answers_step }
        end

        def journeys_metadata
          return {} if @registry.journeys.empty?

          { journeys: @registry.journeys.dup, journey: @wizard.journey&.to_sym }
        end

        def build_root_step
          @registry.potential_root_nodes.presence || @registry.root_node
        end

        def build_steps_metadata
          @registry.nodes.each_with_object({}) do |(id, node), hash|
            hash[id] = {
              class: node.klass.name,
              label: @registry.step_labels[id],
            }

            next unless node.skippable?

            hash[id].merge!(
              skippable?: node.skippable?,
              skip_when: node.skip_when,
            )
          end
        end

        def build_all_transitions_metadata(transitions = [])
          @registry.edges.each do |edge|
            transitions << { from: edge.from, to: edge.to, type: :simple, label: nil }
          end

          @registry.conditional_edges.each do |edge|
            transitions << {
              from: edge.from,
              when: edge.when_original,
              then: edge.then,
              else: edge.else,
              type: :conditional,
              label: edge.label,
            }
          end

          @registry.multiple_conditional_edges.each do |edge|
            transitions << {
              from: edge.from,
              branches: edge.branches.map { |b| { when: b[:when_original], then: b[:then], label: b[:label] } },
              default: edge.default,
              type: :multiple_conditional,
              label: edge.label,
            }
          end

          @registry.custom_branching_edges.each do |edge|
            transitions << {
              from: edge.from,
              type: :custom_branching,
              potential_transitions: edge.potential_transitions,
            }
          end

          transitions
        end

        def build_counts_metadata
          {
            steps: @registry.nodes.size,
            simple_edges: @registry.edges.size,
            conditional_edges: @registry.conditional_edges.size,
            multiple_conditional_edges: @registry.multiple_conditional_edges.size,
            custom_branching_edges: @registry.custom_branching_edges.size,
          }
        end
      end
    end
  end
end
