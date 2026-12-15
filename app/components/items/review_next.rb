# frozen_string_literal: true

module Components
  module Items
    # The "Next" step of a box's review walk on a loose item's page (#1078).
    # The box's review entry sends a pending item no box photo backs to its
    # detail page tagged `from=review`; once the item is confirmed, this links
    # back to that entry (also tagged, so it never falls back to reopening an
    # already-reviewed photo), which routes on to the next pending photo or
    # loose item, or to the box when nothing is left. While the item is still pending
    # it renders an empty placeholder (a Next there would land on this same
    # item again); items#update replaces it after the confirming save. Only an
    # editor on a review-walk visit gets it, so every other visit is unchanged.
    # A loose item opened from the Move-wide queue (`from=review_queue`, #1082)
    # links back to the queue entry instead, which opens the next loose item
    # Move-wide or shows the caught-up state.
    class ReviewNext < Components::Base
      ID = "item-review-next"
      PENDING_STATES = %w[pending_review needs_correction].freeze
      ORIGINS = [BackLink::REVIEW, BackLink::REVIEW_QUEUE].freeze

      #: (untyped origin, untyped editable) -> bool
      def self.applies?(origin, editable) = editable == true && ORIGINS.include?(origin[:from])

      #: (move: untyped, item: untyped, origin: Hash[Symbol, String]) -> void
      def initialize(move:, item:, origin:)
        @move = move
        @item = item
        @origin = origin
      end

      #: () -> void
      def view_template
        div(id: ID) do
          next if PENDING_STATES.include?(@item.review_state)

          div(class: "mt-4") do
            render Components::Ui::Button.new(
              label: I18n.t("items.show.review_next"),
              href: next_href,
              icon: Components::Icons::ChevronRight
            )
          end
        end
      end

      private

      #: () -> String
      def next_href
        return move_review_path(@move, from: BackLink::REVIEW_QUEUE) if @origin[:from] == BackLink::REVIEW_QUEUE

        move_box_review_path(@move, @item.box, from: BackLink::REVIEW)
      end
    end
  end
end
