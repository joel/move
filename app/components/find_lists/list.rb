# frozen_string_literal: true

module Components
  module FindLists
    # The find list body (#730): count summary + Clear found, then the pins
    # grouped by box — "Box 7 · Bedroom" headers linking to the box detail's
    # in-place unpacking checklist (the header locates, rows enumerate —
    # inverting the gallery-group presentation). Stable id so every stream
    # replaces this guaranteed-present wrapper (the Vocabularies pattern), and
    # the empty↔populated boundary lives in one place.
    class List < Components::Base
      include Phlex::Rails::Helpers::ButtonTo

      ID = "find-list"

      SORT_ID = "find-list-sort"

      #: (move: untyped, entries: untyped, editable: untyped, ?sort_key: String) -> void
      def initialize(move:, entries:, editable:, sort_key: FindListEntry::DEFAULT_SORT)
        @move = move
        @entries = entries.to_a
        @editable = editable
        @sort_key = sort_key
        @found = @entries.count { |entry| entry.item.removed? }
      end

      #: () -> void
      def view_template
        div(id: ID, class: "flex flex-col gap-stack-gap") do
          @entries.any? ? body : empty_state
        end
      end

      private

      #: () -> untyped
      def body
        summary_bar
        groups = @entries.group_by { |entry| entry.item.box }
        labels = box_labels(groups.keys)
        groups.each do |box, entries|
          box_group(box, entries, labels.fetch(box.id))
        end
      end

      #: () -> untyped
      def summary_bar
        div(class: "flex flex-wrap items-center justify-between gap-3 px-2") do
          span(class: "text-label-caps uppercase text-muted") do
            I18n.t("find_lists.show.found_count", found: @found, total: @entries.size)
          end
          div(class: "flex flex-wrap items-center gap-3") do
            clear_found_control if @found.positive?
            sort_control
          end
        end
      end

      # The active order, visible and changeable (#849, UX rule 2) — the
      # Boxes home's auto-submitting GET select (Phlex blocks inline on*
      # handlers, so the `auto-submit` Stimulus controller submits). The
      # controller remembers the choice (rule 4). Stable id so refocus keeps
      # keyboard focus across a list replace.

      #: () -> untyped
      def sort_control
        form(action: view_context.move_find_list_path(@move), method: "get",
             data: { controller: "auto-submit" }) do
          label(class: "flex items-center gap-2 text-label-caps uppercase text-muted") do
            span { I18n.t("find_lists.show.sort.label") }
            select(
              id: SORT_ID, name: "sort",
              data: { action: "change->auto-submit#submit" },
              class: "rounded-full border border-card-border bg-card px-4 py-2 text-body-md " \
                     "normal-case tracking-normal text-text-warm focus:outline-none " \
                     "focus:ring-2 focus:ring-accent-sage/40"
            ) do
              FindListEntry::SORTS.each_key do |key|
                option(value: key, selected: key == @sort_key) { I18n.t("find_lists.show.sort.#{key}") }
              end
            end
          end
        end
      end

      #: () -> untyped
      def clear_found_control
        button_to(view_context.move_find_list_clear_found_path(@move),
                  method: :delete,
                  class: "rounded-full px-4 py-1.5 text-label-caps uppercase text-accent-sage " \
                         "transition hover:bg-accent-sage/15") do
          I18n.t("find_lists.show.clear_found")
        end
      end

      #: (untyped box, untyped entries, String label) -> untyped
      def box_group(box, entries, label)
        section(class: "flex flex-col gap-2") do
          a(href: view_context.move_box_path(@move, box),
            class: "flex items-center gap-2 px-2 text-headline-md text-text-warm transition " \
                   "hover:text-accent-sage") do
            render Components::Icons::Boxes.new(css: "h-5 w-5 text-accent-sage")
            plain label
            render Components::Icons::ChevronRight.new(css: "h-4 w-4 text-muted")
          end
          ul(class: "flex flex-col gap-2") do
            entries.each do |entry|
              render Components::FindLists::Row.new(move: @move, entry: entry, editable: @editable)
            end
          end
        end
      end

      # Header labels keyed by box id, from the boxes already loaded. Boxes "1"
      # and "01" sort as a tie (#1051) and would both read "Box 001" (#1068):
      # Box.distinct_padded_labels keeps their raw numbers instead.

      #: (Array[untyped] boxes) -> Hash[untyped, String]
      def box_labels(boxes)
        numbers = Box.distinct_padded_labels(boxes.map { |box| [box.id, box.number] })
        boxes.to_h do |box|
          parts = [I18n.t("find_lists.show.box_label", number: numbers.fetch(box.id))]
          parts << box.room.name if box.room
          [box.id, parts.join(" · ")]
        end
      end

      #: () -> untyped
      def empty_state
        render Components::Ui::EmptyState.new(
          icon: Components::Icons::Search,
          title: I18n.t("find_lists.show.empty.title"),
          description: I18n.t("find_lists.show.empty.description")
        )
        div(class: "flex justify-center") do
          a(href: view_context.move_search_path(@move),
            class: Components::Ui::Button.classes(variant: :secondary)) do
            I18n.t("find_lists.show.empty.cta")
          end
        end
      end
    end
  end
end
