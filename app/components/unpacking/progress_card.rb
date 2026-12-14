# frozen_string_literal: true

module Components
  module Unpacking
    # E3 — the sticky progress card (remaining count + progress bar). Extracted
    # with a stable id so UnpackingController can Turbo-Stream-replace just this
    # region after each remove/restore tap, without re-rendering the checklist.
    #
    # After an unpack tap it also carries ONE status line, "Unpacked <name>"
    # with an Undo (the existing restore), so the result of the tap stays in
    # view while the row lands in the Unpacked section below the fold (#1109,
    # UX rule 1). The next tap replaces the line, so it never stacks like a
    # toast; a restore or a full render clears it.
    #
    # The count and the status text are polite live regions. They are always
    # rendered (the status one empty when there's nothing to say) and the
    # controller streams this card with morph, so the region nodes stay in the
    # DOM and screen readers announce the change.
    class ProgressCard < Components::Base
      include Phlex::Rails::Helpers::ButtonTo

      ID = "unpacking-progress-card"
      COUNT_ID = "unpacking-progress-count"
      STATUS_ID = "unpacking-progress-status"

      #: (remaining_count: untyped, total: untyped, ?last_unpacked: untyped, ?move: untyped, ?box: untyped, ?editable: untyped) -> void
      def initialize(remaining_count:, total:, last_unpacked: nil, move: nil, box: nil, editable: false)
        @remaining_count = remaining_count
        @total = total
        @last_unpacked = last_unpacked
        @move = move
        @box = box
        @editable = editable
      end

      #: () -> void
      def view_template
        # Sticky so the remaining count stays in view while the list scrolls
        # (D10 §6). Sits below the mobile top bar.
        div(id: ID, class: "sticky top-20 z-10 lg:top-4") do
          render Components::Ui::Card.new(padding: "p-4") do
            div(class: "flex items-center justify-between") do
              span(class: "text-body-lg text-text-warm") { I18n.t("unpacking.progress") }
              span(id: COUNT_ID, class: "text-body-md text-accent-sage", **live_region) do
                I18n.t("unpacking.remaining_count", count: @remaining_count, total: @total)
              end
            end
            # One flex item (margin, not the card's gap): the empty status
            # region must add no space when there is nothing to say (rule 3).
            div do
              render Components::Ui::ProgressBar.new(value: @total - @remaining_count, max: [@total, 1].max)
              status_line
            end
          end
        end
      end

      private

      #: () -> Hash[Symbol, untyped]
      def live_region = { role: "status", aria: { live: "polite", atomic: "true" } }

      #: () -> bool
      def status? = !@last_unpacked.nil? && @editable == true

      # The Undo sits beside the live region, not inside it, so the
      # announcement is just "Unpacked <name>".

      #: () -> untyped
      def status_line
        div(class: status? ? "mt-3 flex items-center justify-between gap-3" : nil) do
          p(id: STATUS_ID, class: "min-w-0 truncate text-body-md text-muted", **live_region) do
            I18n.t("unpacking.status.unpacked", name: @last_unpacked.name) if status?
          end
          undo_button if status?
        end
      end

      #: () -> untyped
      def undo_button
        item = @last_unpacked
        button_to(
          move_box_unpacking_restore_path(@move, @box, item),
          method: :patch,
          # Focus follows the item back to its Remaining row (#1030 refocus).
          form: { class: "shrink-0", data: { refocus_to: ItemRow.dom_id(item, :remaining) } },
          class: "rounded-full px-3 py-1 text-label-caps uppercase text-accent-sage " \
                 "transition hover:bg-surface-container-high active:scale-[0.98]",
          aria: { label: I18n.t("unpacking.status.undo_label", name: item.name) }
        ) { I18n.t("unpacking.undo") }
      end
    end
  end
end
