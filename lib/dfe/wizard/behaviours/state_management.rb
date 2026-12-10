module DfE
  module Wizard
    module Behaviours
      # State management and data persistence
      #
      # Provides high-level API for reading/writing wizard state with automatic
      # transformation between flat repository storage and nested step structure.
      #
      # ## Architecture
      #
      # - **Repository**: Stores flat hash internally for efficiency
      # - **Wizard**: Transforms to/from `{ steps: {...} }` structure externally
      # - **State Store**: Delegates read/write to repository
      #
      # ## Data Flow
      #
      # **Reading (Repository → Wizard API):**
      # ```
      # Repository: { first_name: 'John', email: 'john@example.com', user_id: 123 }
      #      ↓ unflatten_state
      # Wizard API: {
      #   steps: {
      #     personal_details: { first_name: 'John' },
      #     contact: { email: 'john@example.com' }
      #   },
      #   user_id: 123
      # }
      # ```
      #
      # **Writing (Wizard API → Repository):**
      # ```
      # Wizard API: { steps: { personal_details: { first_name: 'Jane' } } }
      #      ↓ flatten_state
      # Repository: { first_name: 'Jane' }
      # ```
      #
      # @api public
      module StateManagement
        # Get or create the steps operator configuration
        #
        # Returns the wizard's configured steps_operator, or creates a default one
        # if the wizard doesn't explicitly define {#steps_operator}.
        #
        # ## Default Behavior
        #
        # If your wizard doesn't define a `steps_operator` method, this provides:
        # - **All steps**: Default to [Validate, Persist] operations
        # - **No filtering**: Same operations run for all steps
        # - **Extensible**: Override `steps_operator` in your wizard to customize
        #
        # ## Examples
        #
        # ### No custom steps_operator (uses default)
        # ```
        # class MyWizard
        #   include DfE::Wizard
        # Don't define steps_operator - uses defaults!
        # All steps: [Validate, Persist]
        # end
        # ```
        #
        # ### Custom operations for specific steps
        #
        # ```
        # class MyWizard
        #   include DfE::Wizard
        #
        #   def steps_operator
        #       StepsOperator::Builder.draw(wizard: self, callable: state_store) do |b|
        #         # use: option replaces all defaults so you need to add Validate
        #         b.on_step(:payment, use: [Validate, ProcessPayment, Persist])
        #         b.on_step(:notification, use: [SendNotification])
        #
        #         # add just add to Validate, Persist defaults,
        #         # you can use to do extra tasks
        #         b.on_step(:notification, add: [SomeAPICall])
        #       end
        #     end
        #   end
        # ```
        #
        # ### Per-step operation override
        # ```
        # def steps_operator
        #   StepsOperator::Builder.draw(wizard: self, callable: state_store) do |b|
        #     b.on_step(:review, use: [])  # Skip all operations
        #     b.on_step(:final, use: [Validate, Persist, SubmitToAPI])
        #   end
        # end
        # ```
        #
        # @return [DfE::Wizard::StepsOperator::Builder] Configured steps operator
        # @raise [NotImplementedError] If wizard doesn't define steps_operator and no default available
        #
        # @see StepsOperator::Builder For custom configuration
        # @api public
        def steps_operator
          @steps_operator ||= DfE::Wizard::StepsOperator::Builder.draw(
            wizard: self,
            callable: state_store,
          ) do |_builder|
            # Default: all steps use [Validate, Persist]
            # No explicit configuration needed
          end
        end

        # Read complete wizard data with nested step structure
        #
        # Returns all persisted state transformed from flat repository storage
        # to nested `{ steps: {...} }` structure. Includes all steps (even
        # unreachable) plus metadata.
        #
        # Use {#data} for filtered view (reachable steps only).
        #
        # @return [Hash] All persisted state with nested steps
        #
        # @example
        #   wizard.raw_data
        #   # => {
        #   #   steps: {
        #   #     personal_details: { name: 'John' },
        #   #     contact: { email: 'john@example.com' },
        #   #     company: { name: 'ACME' }  # May be unreachable
        #   #   },
        #   #   user_id: 123,
        #   #   completed: true
        #   # }
        #
        # @see #data For filtered view (reachable steps only)
        # @api public
        def raw_data
          flat_hash = state_store.read
          unflatten_state(flat_hash).tap do |nested_data|
            log_state_read(data: nested_data)
          end
        end

        # Read data for specific step (unfiltered)
        #
        # Returns step data regardless of whether step is in current flow.
        # Useful for diagnostics and viewing unreachable branch data.
        #
        # @param step_id [Symbol] Step identifier
        # @return [Hash] Step data from `{ steps: { step_id: {...} } }` structure
        #
        # @example Reachable step
        #   wizard.raw_step_data(:personal_details)
        #   # => { name: 'John', email: 'john@example.com' }
        #
        # @example Unreachable step (still returns data if exists)
        #   wizard.raw_step_data(:company_details)  # User chose individual path
        #   # => { company_name: 'ACME' }  # Returns data even though unreachable
        #
        # @see #step_data For filtered view (returns {} if unreachable)
        # @api public
        def raw_step_data(step_id)
          raw_data.dig(:steps, step_id) || {}
        end

        # Check if step has any data (ignoring flow)
        #
        # Returns true if step has data, regardless of whether step is
        # currently reachable in the flow.
        #
        # @param step_id [Symbol] Step identifier
        # @return [Boolean] true if step has data
        #
        # @example
        #   wizard.step_data_exists?(:personal_details)  # => true
        #   wizard.step_data_exists?(:nonexistent)  # => false
        #
        # @api public
        def step_data_exists?(step_id)
          raw_step_data(step_id).present?
        end

        # Get all data from unreachable branches
        #
        # Returns steps with data that are not in the current flow path.
        # Useful for:
        # - Debugging branch logic
        # - Audit trails
        # - Detecting stale data from branch changes
        #
        # @return [Hash] Orphaned step data keyed by step_id
        #
        # @example User switched from business to individual
        #   wizard.orphaned_steps_data
        #   # => {
        #   #   company_details: { company_name: 'ACME', registration_number: '12345' }
        #   # }
        #
        # @see #data For view excluding orphaned data
        # @api public
        def orphaned_steps_data
          all_steps = raw_data[:steps] || {}
          all_steps.except(*flow_path)
        end

        # Clear the answers of steps that are no longer on the path
        #
        # A change can take steps off the path: changing funding from fee to
        # salary leaves the student visa answer behind. Left in the store, such
        # an answer can be read by mistake, and is silently reused if the step
        # comes back. Clearing it means the step starts blank when it returns,
        # so the user answers it again.
        #
        # Off the path means: not on the path from the root to the check
        # answers step, over the current answers, and not reachable from the
        # check answers step (so answers after it, like a declaration, stay).
        # A blank answer can hide the steps after it, so called directly it
        # clears their answers too. {#clear_off_path_answers?} holds off until
        # the steps ahead of a save are answered.
        #
        # Kept as well: the answers of steps with `skip_when` (the app may fill
        # them in while the step is skipped), and any attribute that a kept
        # step also declares.
        #
        # Answers are set to nil, which every repository supports (with
        # `Repository::Model`, the columns are set to NULL). When the path does
        # not reach check answers, nothing is cleared.
        #
        # Call it after a step saves during a change, and before the final
        # submission.
        #
        # @return [Array<Symbol>] IDs of the steps whose answers were cleared
        # @raise [ArgumentError] If the graph declares no check answers step
        #
        # @example Funding changed from fee to salary
        #   wizard.clear_off_path_answers
        #   # => [:student_visa, :deadline_required, :deadline_at]
        #
        # @see #orphaned_steps_data For the answers off the path to the current step
        # @api public
        def clear_off_path_answers
          review_step = check_answers_step
          raise ArgumentError, 'Declare the check answers step with graph.check_answers' unless review_step

          on_path = flow_path(review_step)
          return [] if on_path.empty?

          kept = on_path | steps_after(review_step) | skippable_steps
          answered = (raw_data[:steps] || {}).keys.select { |step_id| answered_step?(step_id) }
          kept_attributes = kept.flat_map { |step_id| step_attribute_names(step_id) }

          cleared = (answered.map(&:to_sym) - kept)
                    .index_with { |step_id| step_attribute_names(step_id) - kept_attributes }
                    .reject { |_step_id, attributes| attributes.empty? }
          return [] if cleared.empty?

          state_store.write(cleared.values.flatten.index_with(nil))
          cleared.keys
        end

        # Whether saving the current step should clear the answers off the path
        #
        # Only a step on the path (including the steps after check answers)
        # says something about the path. A step saved from off it (opened from
        # a bookmark, say) changes no branch, and clearing would throw away the
        # answer it just saved. False when the graph declares no check answers
        # step, since there is no path to clear against.
        #
        # False too while a step ahead of it, on the path to check answers, is
        # not valid. A blank answer a change brought in decides no branch yet,
        # so the steps after it could still come back: after fee becomes
        # salary, the deadline answers are kept until the skilled worker visa
        # is answered. Steps before it are not checked, so an old answer that
        # no longer validates (and that an edit may not show) does not stop
        # the clearing. A step after check answers has none ahead, so the
        # whole path to check answers must be valid.
        #
        # It is asked over the answers just saved, so a step whose own answer
        # takes it off the path (a `skip_when` that reads it) is not cleared.
        # Override it to change when answers are cleared.
        #
        # @return [Boolean]
        #
        # @example After saving the step
        #   wizard.clear_off_path_answers if wizard.clear_off_path_answers?
        #
        # @see #clear_off_path_answers
        # @api public
        def clear_off_path_answers?
          return false if check_answers_step.nil? || !in_flow?(current_step_name)

          ahead = flow_path(check_answers_step, from: current_step_name)
          return valid_path_to?(check_answers_step) if ahead.empty? # after check answers

          ahead[1...-1].all? { |step_id| valid?(step_id) }
        end

        # Save current step using configured operations pipeline
        #
        # Gets the configured operations for the current step from `steps_operator`,
        # then executes them in sequence via the callable (typically state_store).
        # Returns true only if all operations succeed.
        #
        # Default pipeline: [Validate, Persist]
        # - Validate runs first (can be skipped with `use: [...]`)
        # - Persist runs after (can be replaced entirely)
        #
        # **Fails fast**: stops and returns false on first failed operation.
        #
        # Once every operation succeeds, a wizard with
        # {CheckYourAnswers#review_navigation? review_navigation?} on keeps its
        # review navigation: it records the step during a change and clears
        # the answers off the path. That runs whatever the step's operations.
        #
        # @return [Boolean] true if all operations succeeded, false if any failed
        #
        # @example With default operations
        #   wizard.save_current_step  # Runs Validate, then Persist
        #   # => true if valid and persisted, false if validation failed
        #
        # @example With custom operations (see steps_operator in your wizard)
        #   def steps_operator
        #     StepsOperator::Builder.draw(wizard: self, callable: state_store) do |b|
        #       b.on_step(:payment, use: [Validate, ProcessPayment, Persist])
        #     end
        #   end
        #
        # @see StepsOperator::Builder
        # @see Operations
        # @api public
        def save_current_step
          operations = steps_operator.operations_for(current_step_name)
          ahead_before = review_path_ahead if review_navigation? && return_to_review?

          operations.each do |operation_class|
            result = execute_operation(operation_class:, step: current_step)

            return false unless result && result[:success]
          end

          keep_review_navigation(ahead_before) if review_navigation?
          true
        end

        # Executes a given operation class on a specific step, delegating to
        # the configured callable.
        #
        # This method acts as a thin wrapper around the actual execution call,
        # respecting the concept of encapsulation.
        #
        # It forwards the operation class and step object to the current steps
        # operator's callable, which typically is a repository or similar
        # persistence layer capable of executing operations.
        #
        # It simplifies the process of executing an operation within the
        # wizard's context, allowing you to invoke operations directly and
        # inline, while adhering to the law of demeter.
        #
        # @param operation_class [Class] The class of the operation to execute.
        # Must respond to `new(repository:, step:).execute`.
        #   Example: `Validate`, `CreateMyRecordOnSpecificConditions`.
        #
        # @param step [Object] The current step object instance (or step data object)
        #   that contains the data to be validated, persisted, or manipulated.
        #   Example: an instance including `ActiveModel::Model` or custom step class.
        #
        # @return [Hash] The result hash returned by the operation's `execute` method.
        #   Typically contains at least:
        #   - `:success` [Boolean] indicating the success of the operation.
        #   - Optional `:errors` [Hash] with validation errors if success is false.
        #
        # @example Basic usage
        #   result = execute_operation(operation_class: Validate, step: current_step)
        #   if result[:success]
        #     # Proceed
        #   else
        #     # Handle errors
        #   end
        #
        # @example Usage within wizard context
        #   def save_current_step
        #     result = execute_operation(operation_class: Validate, step: current_step)
        #     unless result[:success]
        #       # handle validation errors
        #     end
        #   end
        #
        # @see #steps_operator for accessing the current operations configuration
        #
        def execute_operation(operation_class:, step:)
          steps_operator.callable.execute_operation(operation_class:, step:)
        end

        # Write arbitrary data to state (merge)
        #
        # Merges provided data into wizard state. Handles both nested
        # `{ steps: {...} }` structure and flat metadata updates.
        #
        # @param updates [Hash] Data to merge into state
        # @return [void]
        #
        # @example Update metadata
        #   wizard.write_state(user_id: 1, submitted_at: Time.current)
        #
        # @example Update step data (auto-flattens)
        #   wizard.write_state(
        #     steps: { personal_details: { name: 'Jane' } }
        #   )
        #
        # @api public
        def write_state(updates)
          if updates.key?(:steps)
            # Contains nested steps, flatten before writing
            flat_updates = flatten_state(updates)
            state_store.write(flat_updates)
          else
            # Pure metadata, write directly
            state_store.write(updates)
          end
        end

        # Clear all wizard data (destructive)
        #
        # **WARNING**: Removes all data including:
        # - All step data (reachable and unreachable)
        # - All metadata
        # - Completion flags
        #
        # Cannot be undone. Use with caution.
        #
        # @return [void]
        #
        # @example Reset wizard to initial state
        #   wizard.clear_state
        #   wizard.raw_data  # => {}
        #
        # @api public
        def clear_state
          state_store.clear
        end

        # Read wizard data, filtered to reachable steps only
        #
        # Returns only steps currently reachable in the wizard flow.
        # Steps in unreachable branches (due to conditional logic) are excluded.
        #
        # **This is the recommended method for accessing wizard data** as it
        # provides a clean view without stale branch data.
        #
        # @return [Hash] Data from reachable steps with `{ steps: {...} }` structure
        #
        # @example User chose "individual" path
        #   wizard.data
        #   # => {
        #   #   steps: {
        #   #     personal_details: { name: 'John' },
        #   #     account_type: { account_type: 'individual' },
        #   #     verification: { type: 'email' }
        #   #   },
        #   #   user_id: 123
        #   # }
        #   # Note: company_details excluded (unreachable in individual path)
        #
        # @see #raw_data For unfiltered view (all steps)
        # @api public
        def data
          all_data = raw_data
          reachable_steps = flow_path

          all_steps = all_data[:steps] || {}
          filtered_steps = all_steps.slice(*reachable_steps)

          all_data.merge(steps: filtered_steps)
        end

        # Read step data, only if it's in the current path
        #
        # Returns step data only if the step is currently reachable.
        # Returns empty hash if:
        # - Step has no data
        # - Step is unreachable (in a different branch)
        # - Step doesn't exist
        #
        # @param step_id [Symbol] The step identifier
        # @return [Hash] Step data or {} if unreachable/empty
        #
        # @example Step is reachable and has data
        #   wizard.step_data(:personal_details)
        #   # => { name: 'John', email: 'john@example.com' }
        #
        # @example Step is in unreachable branch
        #   wizard.step_data(:company_details)  # User chose individual
        #   # => {}
        #
        # @see #raw_step_data For unfiltered reads
        # @api public
        def step_data(step_id)
          data.dig(:steps, step_id) || {}
        end

        # Check if user has saved data for a step in current flow
        #
        # Returns true only if:
        # - Step is in the current reachable flow
        # - Step has non-empty data
        #
        # @param step_id [Symbol] The step identifier
        # @return [Boolean] true if step has saved data in current flow
        #
        # @example Step with data in current flow
        #   wizard.saved?(:personal_details)  # => true
        #
        # @example Step unreachable (even if data exists)
        #   wizard.saved?(:company_details)  # User chose individual
        #   # => false (unreachable, so considered "not saved")
        #
        # @see #step_data_exists? For unfiltered check
        # @api public
        def saved?(step_id)
          step_data(step_id).present?
        end

        # Get saved path: array of steps with data in current flow
        #
        # Returns array of step IDs where user has entered data,
        # filtered to current flow path. Steps appear in flow order.
        #
        # May be shorter than {Navigation#flow_path} if user hasn't
        # completed all steps.
        #
        # @return [Array<Symbol>] Steps with saved data in current flow
        #
        # @example Partial completion
        #   # flow_path: [:name, :email, :verification, :review]
        #   wizard.saved_path
        #   # => [:name, :email]  # User stopped at email step
        #
        # @example After branch change
        #   # User switched from business to individual path
        #   wizard.saved_path
        #   # => [:personal_details, :account_type]
        #   # Note: company_details excluded (now unreachable)
        #
        # @see Navigation#flow_path For complete flow
        # @see #saved? For individual step checks
        # @api public
        def saved_path
          flow_path.select { |step_id| saved?(step_id) }
        end

        # Mark wizard as completed without clearing data
        #
        # Sets a completion flag and timestamp in state. Data is preserved
        # for recovery, audit, or analytics purposes.
        #
        # Useful for:
        # - Allowing browser back/recovery after completion
        # - Audit trails and compliance
        # - Analytics (track completion time)
        # - Implementing undo functionality
        #
        # Unlike {#clear_state}, this preserves all wizard data.
        #
        # @return [void]
        #
        # @example
        #   wizard.mark_completed
        #   wizard.completed?  # => true
        #   wizard.completed_at  # => 2025-11-22 22:03:00 +0000
        #
        # @see #completed?
        # @see #completed_at
        # @api public
        def mark_completed
          completed_at = Time.current
          state_store.write(completed: true, completed_at: completed_at)
        end

        # Check if wizard is marked as completed
        #
        # @return [Boolean] True if {#mark_completed} has been called
        #
        # @example
        #   wizard.completed?  # => false
        #   wizard.mark_completed
        #   wizard.completed?  # => true
        #
        # @see #mark_completed
        # @api public
        def completed?
          raw_data[:completed].present?
        end

        # Get completion timestamp
        #
        # Returns the timestamp when {#mark_completed} was called.
        # Returns nil if wizard has not been marked as completed.
        #
        # @return [Time, nil] Completion timestamp or nil
        #
        # @example
        #   wizard.completed_at
        #   # => 2025-11-22 22:03:00 +0000
        #
        # @example Not yet completed
        #   wizard.completed_at  # => nil
        #
        # @see #mark_completed
        # @api public
        def completed_at
          raw_data[:completed_at]
        end

        # Set wizard-level metadata
        #
        # Store arbitrary metadata without interfering with step data structure.
        # Useful for tracking context like user_id, session info, IP address,
        # form version, etc.
        #
        # Metadata is preserved across step navigation and branch changes.
        #
        # @param key [Symbol, String] Metadata key
        # @param value [Object] Metadata value (must be serializable)
        # @return [void]
        #
        # @example Track user context
        #   wizard.set_metadata(:user_id, 123)
        #   wizard.set_metadata(:ip_address, request.remote_ip)
        #   wizard.set_metadata(:form_version, 2)
        #
        # @example Track timing
        #   wizard.set_metadata(:started_at, Time.current)
        #
        # @see #get_metadata
        # @see #all_metadata
        # @api public
        def set_metadata(key, value)
          state_store.write(key => value)
        end

        # Retrieve wizard metadata
        #
        # @param key [Symbol, String] Metadata key
        # @param default [Object] Default value if key not found
        # @return [Object] Metadata value or default
        #
        # @example
        #   wizard.get_metadata(:user_id)
        #   # => 123
        #
        # @example With default value
        #   wizard.get_metadata(:missing_key, default: 'N/A')
        #   # => "N/A"
        #
        # @see #set_metadata
        # @api public
        def get_metadata(key, default: nil)
          raw_data.fetch(key.to_sym, default)
        end

        # Get all metadata (non-step data)
        #
        # Returns everything from state except the `:steps` key.
        # Includes completion flags, timestamps, custom metadata, etc.
        #
        # @return [Hash] All metadata
        #
        # @example
        #   wizard.all_metadata
        #   # => {
        #   #   user_id: 123,
        #   #   completed: true,
        #   #   completed_at: 2025-11-22 22:03:00 +0000,
        #   #   ip_address: '127.0.0.1',
        #   #   form_version: 2
        #   # }
        #
        # @see #set_metadata
        # @see #get_metadata
        # @api public
        def all_metadata
          raw_data.except(:steps)
        end

        private

        # Transform flat repository hash to nested step structure
        #
        # Groups attributes by their owning step and creates the external
        # `{ steps: {...} }` structure. Non-step attributes become metadata.
        #
        # @param flat_hash [Hash] Flat hash from repository
        # @return [Hash] Nested structure with `:steps` key
        #
        # @example
        #   flat = {
        #     first_name: 'John',
        #     email: 'john@example.com',
        #     user_id: 123,
        #     completed: true
        #   }
        #   unflatten_state(flat)
        #   # => {
        #   #   steps: {
        #   #     personal_details: { first_name: 'John' },
        #   #     contact: { email: 'john@example.com' }
        #   #   },
        #   #   user_id: 123,
        #   #   completed: true
        #   # }
        #
        # @api private
        def unflatten_state(flat_hash)
          steps = {}
          metadata = {}

          flat_hash.each do |key, value|
            # Find which step owns this attribute
            step_id = find_step_for_attribute(key)

            if step_id
              steps[step_id] ||= {}
              steps[step_id][key.to_sym] = value
            else
              # Not a step attribute, must be metadata
              metadata[key.to_sym] = value
            end
          end

          metadata.merge(steps: steps)
        end

        # Transform nested step structure to flat repository hash
        #
        # Flattens `{ steps: {...} }` structure to single-level hash
        # for efficient repository storage.
        #
        # @param nested_hash [Hash] Nested structure with `:steps` key
        # @return [Hash] Flat hash for repository
        #
        # @example
        #   nested = {
        #     steps: {
        #       personal_details: { first_name: 'John' },
        #       contact: { email: 'john@example.com' }
        #     },
        #     user_id: 123
        #   }
        #   flatten_state(nested)
        #   # => {
        #   #   first_name: 'John',
        #   #   email: 'john@example.com',
        #   #   user_id: 123
        #   # }
        #
        # @api private
        def flatten_state(nested_hash)
          flat = {}

          # Extract and flatten steps
          nested_hash[:steps]&.each_value do |step_data|
            flat.merge!(step_data)
          end

          # Extract metadata (everything except :steps)
          metadata = nested_hash.except(:steps)
          flat.merge!(metadata)

          flat
        end

        # Whether the store holds an answer for the step: any of its
        # attributes not nil. A blank answer ("" or []) counts.
        def answered_step?(step_id)
          raw_step_data(step_id).values.any? { |value| !value.nil? }
        end

        # Steps reachable from a step, over the current answers
        def steps_after(step_id)
          (step_definitions.keys.map(&:to_sym) - [step_id]).select { |other| flow_path(other, from: step_id).any? }
        end

        # Steps declared with skip_when
        def skippable_steps
          steps_processor.metadata.fetch(:steps, {}).select { |_step_id, data| data[:skippable?] }.keys
        end

        def step_attribute_names(step_id)
          step_class = find_step(step_id)
          step_class.respond_to?(:attribute_names) ? step_class.attribute_names.map(&:to_sym) : []
        end

        # Find which step owns an attribute
        #
        # Searches through all step definitions to find the step class
        # that declares the given attribute.
        #
        # @param attribute_name [Symbol, String] Attribute name
        # @return [Symbol, nil] Step ID that owns attribute, or nil if not found
        #
        # @example
        #   find_step_for_attribute(:first_name)  # => :personal_details
        #   find_step_for_attribute(:email)  # => :contact
        #   find_step_for_attribute(:user_id)  # => nil (metadata, not a step attribute)
        #
        # @api private
        def find_step_for_attribute(attribute_name)
          result = steps_processor.step_definitions.find do |_, step_class|
            next unless step_class.respond_to?(:attribute_names)

            step_class.attribute_names.map(&:to_sym).include?(attribute_name.to_sym)
          end

          result[0] if result
        end
      end
    end
  end
end
