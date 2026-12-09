# frozen_string_literal: true

module Components
  module Boxes
    # The box detail's review-badge slot (#1074). Always rendered, so the
    # unpacking toggles' Turbo Stream has a stable target whether or not the
    # badge is showing: it fills the slot when the box becomes reviewable
    # (restoring a pending item) and empties it when it stops being reviewable
    # (unpacking the last pending item of a box with no walkable photo).
    # `display: contents` keeps an empty slot from adding a flex gap.
    class ReviewBanner < Components::Base
      ID = "box-review-banner"

      #: (move: untyped, box: untyped, pending_count: Integer, reviewable: bool) -> void
      def initialize(move:, box:, pending_count:, reviewable:)
        @move = move
        @box = box
        @pending_count = pending_count
        @reviewable = reviewable
      end

      #: () -> void
      def view_template
        div(id: ID, class: "contents") do
          if @reviewable
            div(class: "px-2") do
              render Components::BoxReviewBadge.new(move: @move, box: @box, pending_count: @pending_count)
            end
          end
        end
      end
    end
  end
end
