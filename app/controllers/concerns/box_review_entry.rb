# frozen_string_literal: true

# Whether a box's review entry (the permanent review badge, #373) has anywhere
# to go — shared by the full box render (BoxesController#show) and the
# unpacking toggles' Turbo re-render (UnpackingController), so the two can't
# drift apart (#1074). Expects the including controller to set @box.
# NB: concern modules are unchecked by Steep (Steepfile note); this module's
# surface is declared in sig/concerns.rbs like the other controller concerns.
module BoxReviewEntry
  extend ActiveSupport::Concern

  private

  # The box's real-capture photos that produced an item — the per-photo review
  # walk's membership (mirrors ReviewsController#review_media, so a moved-in
  # item's foreign source photo doesn't count). not_generated excludes
  # AI-generated item images (#416): they never had a recognition run, so they
  # must not be review-walkable nor flip the box to an "all reviewed" state.
  def box_review_media_ids
    @box.media.not_generated
        .where(id: @box.items.where.not(source_media_id: nil).select(:source_media_id))
        .ids
  end

  # The badge shows when the box has a walkable photo, OR any unreviewed in-box
  # item, which the entry routes to its detail page when no photo backs it
  # (#1061/#1067/#1070). Green when nothing is pending, tertiary otherwise.
  def box_reviewable?(review_media_ids, pending_count)
    review_media_ids.any? || pending_count.positive?
  end
end
