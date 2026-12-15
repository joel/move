# frozen_string_literal: true

module Components
  # B1 — the permanent "review items" badge above the box gallery, linking into the
  # C2 per-photo review walk. Sage (success) once every item is reviewed, tertiary
  # (the app-wide pending_review colour) while items still await review. Rendered
  # inside Components::Boxes::ReviewBanner whenever the box is reviewable
  # (BoxReviewEntry: a review-walkable photo or a pending item), so the access
  # stays permanent rather than vanishing the moment the last item is confirmed.
  class BoxReviewBadge < Components::Base
    REVIEWED_TINT = "bg-accent-sage/15 text-accent-sage hover:bg-accent-sage/25"
    PENDING_TINT = "bg-tertiary/15 text-tertiary hover:bg-tertiary/25"

    # The badge's own id (specs, review entry); the unpacking toggles re-stream
    # its always-rendered slot, Components::Boxes::ReviewBanner::ID (#1074).
    ID = "box-review-badge"

    #: (move: untyped, box: untyped, pending_count: untyped) -> void
    def initialize(move:, box:, pending_count:)
      @move = move
      @box = box
      @pending_count = pending_count
    end

    #: () -> void
    def view_template
      reviewed = @pending_count.zero?
      a(id: ID,
        href: move_box_review_path(@move, @box),
        class: "inline-flex items-center gap-1.5 rounded-full px-3 py-1 " \
               "text-label-caps uppercase transition #{reviewed ? REVIEWED_TINT : PENDING_TINT}") do
        if reviewed
          render Components::Icons::Check.new(css: "h-4 w-4")
          plain I18n.t("boxes.show.review_complete")
        else
          plain I18n.t("boxes.show.pending_review", count: @pending_count)
        end
      end
    end
  end
end
