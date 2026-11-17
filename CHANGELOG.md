## [Unreleased]

### Added

- **Journeys: one wizard, several ways through it.** `Wizard.new` takes an
  optional `journey:` (read with `wizard.journey`), and `graph.journey(name)
  { ... }` draws part of the graph only for that journey, so creating a record
  and editing a saved one can be one wizard class. Once a graph declares
  journeys, building the wizard without one of them raises, and a journey
  inside another raises. The graph metadata lists the journeys and the one
  drawn. The graph of a wizard without journeys ignores `journey:`, so
  1.0 wizards are unchanged.

## [1.1.0] - Unreleased

### Added

- **`graph.check_answers :id, StepClass`** declares the check answers page. It
  adds an ordinary node and marks it, so `wizard.check_answers_step` returns it,
  the graph metadata names it, and the generated Markdown, Mermaid and Graphviz
  docs highlight it. A second declaration, or an id that is already a node,
  raises.
- **`flow_path(target, from: step)`** walks the graph from a given step instead
  of the root, over the current answers. Graph and Linear processors support
  it; custom processors without `from:` keep working.
- **Review navigation** in `CheckYourAnswers`, for changes from check answers
  and edits of saved records:
  - `next_step_in_review(finish:, only:)` goes to the first step ahead that
    is not valid (a required question left blank is not valid), or that the
    change brought onto the path with no answer yet, even when valid (an
    optional question, an information page). It skips the other valid steps,
    and otherwise goes to check answers (or `finish:`). It only reads
    state, and returns nil (falling through) on or after check answers or when
    the path ahead does not reach it.
  - `review_added` lists the steps a change brought onto the path that have
    no answer yet. Each save during a change keeps it, with review navigation
    on; a step leaves it once answered or off the path ahead.
  - `review_asks_again(origin)` names steps a change asks even when valid, for
    a check answers row that covers several steps. It returns none by default;
    the steps are asked only when they are on the path ahead.
  - `previous_step_in_review(origin, finish:)` retraces the steps shown in the
    change, recorded with `track_review_step` until `clear_review`.
- **`review_navigation?`** turns the review navigation on for a wizard. It is
  false by default, so 1.0 wizards are unchanged. When a wizard returns true
  (it needs `graph.check_answers`, or drawing the graph raises):
  - Once a step saves (all its operations succeeded, whatever its `use:` or
    `add:`), the wizard keeps the review. During a change it records the step
    for Back links, starting afresh on the step whose Change link was
    followed. On every save of a step on the path, once the steps ahead of it
    on the path to check answers are valid, it clears the answers off the
    path (`clear_off_path_answers?`). It is not an operation: the default
    operations are still Validate and Persist.
  - The graph gets `before_next_step` and `before_previous_step` callbacks
    for `next_step_in_review` and `previous_step_in_review`, after the
    wizard's own callbacks, which win when they return a step.
  - Step paths carry `return_to_review` during a change, except check answers
    and the steps after it.
- **`return_to_review`** reads the step whose Change link was followed from
  the `return_to_review` request param. It gives a Symbol only for a step of
  the wizard other than check answers, and nil for a missing or tampered value.
  **`return_to_review?`** says whether a change is in progress, and
  **`change_path(step_id)`** builds a Change link. `CheckAnswersPresenter`
  now calls `wizard.change_path`, so a wizard that defines its own
  `change_path` is used by the presenter. Wizards can override the reader to
  keep the origin elsewhere.
- **`graph.flow :method_name`** draws a flow: a method on the wizard that
  draws part of the graph. Wizards that share questions (creating a record and
  editing a saved one) draw them once, each with its own ending.
- **`clear_off_path_answers`** sets to nil the answers of steps that a change
  took off the path, so they are not read by mistake and are asked again if
  the step comes back. Answers of `skip_when` steps, and attributes that a kept
  step also declares, are kept. **`clear_off_path_answers?`** says whether to
  clear after saving the current step: only a step on the path says
  something about the path, and only once the steps ahead of it are valid,
  so a blank answer a change brought in does not clear the steps after it.
  Wizards can override it.

### Changed

- `handle_return_to_check_your_answers` defaults its target to the declared
  check answers step.

### Fixed

- `get_metadata` accepts a String key, as documented. It returned the default
  since state keys are normalised to symbols.

## [1.0.0] - 2026-08-20

First stable release. The API is now frozen — subsequent breaking changes will
require a major version.

### Breaking changes

Both affect code written against `1.0.0.beta`. Nothing changes for users of
`0.1.x`, who should read the `1.0.0.beta` notes below as well.

- **`predicate_caller:` is now a required keyword on `StepsProcessor::Graph.draw`.**
  Branching predicates are resolved against an explicit object rather than
  being guessed at, which makes it possible to keep predicates on the state
  store and out of the wizard. Every graph wizard needs updating:

      # before
      DfE::Wizard::StepsProcessor::Graph.draw(self) do |graph|

      # after
      DfE::Wizard::StepsProcessor::Graph.draw(self, predicate_caller: state_store) do |graph|

- **`StateStore` no longer uses `method_missing`.** Assigning
  `attribute_names=` now generates real accessor methods for those attributes,
  so attribute access is visible to `respond_to?`, appears in backtraces, and
  does not silently swallow typos. Reading an attribute that is not declared by
  any step raises `NoMethodError` where it previously fell through to
  `method_missing`. Existing methods on the state store are never overwritten,
  and `step_attributes_methods?` still turns generation off.

### Added

- **`CheckAnswersPresenter`** for building "check your answers" pages, with
  `reviewable_steps`, row grouping, and a `format_value` hook for custom
  formatting.
- `Repository::Model`, `StepsProcessor::Base` and `StepsProcessor::Linear` are
  now autoloaded — they previously had to be required by hand.
- Declared supported versions: Ruby 3.2–3.4 and Rails 7.1–8.1, each combination
  exercised by CI. The `activemodel`/`activesupport` dependencies carry a
  version range for the first time, so incompatibilities surface during
  `bundle install` rather than at runtime.
- MIT licence, now also declared in the gemspec.
- `DfE::Wizard::VERSION` is available after `require 'dfe/wizard'`. It was
  previously declared as an autoload pointing at a file that defines
  `Dfe::Wizard::VERSION` (lowercase `e`), so neither spelling resolved from the
  loaded library. The lowercase constant is retained as an alias.

### Fixed

- Graphviz graph names are sanitised, so wizard class names containing
  characters that are invalid in DOT no longer produce broken output.
- Predicate resolution is applied consistently across `Graph.draw` and the
  graph DSL; some paths previously bypassed it.

### Documentation

- Full README rewrite covering data flow, navigation, repositories, route
  strategies and testing.
- `RELEASING.md` documents the release procedure. Note that this gem is
  distributed via GitHub tags, not RubyGems.

## [1.0.0.beta] - 2025-12-22

- **New step engine**: Replaces the original linear `steps do [...] end` DSL with pluggable steps processors (linear and graph) that support branching, skipped steps, and dynamic root.
- **Richer state model**: Introduces a `StateStore` abstraction and repository layer (in‑memory, session, cache, Redis, model/JSON, wizard state) with optional per‑field encryption, plus `data/raw_data`, `flow_path/saved_path/valid_path`, metadata, and completion flags.
- **First‑class step objects**: Steps are now standalone ActiveModel form objects with typed attributes, `serializable_data`, strong params via `permitted_params`, and value semantics for easier testing.
- **Operations pipeline**: Adds configurable per‑step operations (e.g. validate, persist, custom business actions) via a `steps_operator` builder, instead of hard‑wired “save” behaviour.
- **Navigation and routing**: Standardises navigation (`next_step`, `previous_step`, `path_traversal`, `in_flow?`) and introduces pluggable routing strategies for step URLs.
- **Testing helpers**: Provides an RSpec matcher suite for flow, branching, validity, paths and operations, making wizard behaviour testable at a higher level.
- **Auto‑generated docs**: Adds documentation generators (Markdown, Mermaid, GraphViz) driven from processor metadata, with a rake task pattern for exporting all wizard flows.
- **Logging & introspection**: Adds optional structured logging and inspection helpers so flows, state and branching decisions are observable during development and debugging.

## [0.1.1] - 2024-07-09

- Bugfix step model name:
  Preserve the original i18n_key value when overriding ActiveModel::Model.model_name

    eg.

        RootModule::SubModule::SomeStep # should produce the i18n key
        :root_module/sub_module/some_step

    This will have side effects for everyone that is using 0.1.0

    It is recommend to update the translations to use the full model name of
    your steps.

## [0.1.0] - 2024-06-11

- Initial release
