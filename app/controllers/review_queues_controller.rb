# frozen_string_literal: true

# Move-wide review queue (#654) — the C1 concept reborn at Move level: every
# photo that still holds an unreviewed co-located item, newest capture first
# (#687), with a "Review all" walk that crosses box boundaries (the C2 photo
# screen in queue mode). Runs inside the tenant schema, scoped to one Move. Thin
# and read-only: any member may browse — the walk's own mutations carry the guards.
class ReviewQueuesController < MoveScopedController
  before_action { Current.nav_section = :menu }

  # Same safety valve as the Gallery: bound the grid for a pathological Move.
  # Newest-first means the cap keeps the NEWEST photos (the order is applied in
  # SQL before the limit) — the head of the queue is always the fresh work;
  # older strays surface as the queue drains.
  CAP = 300

  QUEUE_ORIGIN = { from: Components::Items::BackLink::REVIEW_QUEUE }.freeze

  # GET /moves/:move_id/review

  #: () -> untyped
  def show
    authorize! @move, to: :show?, with: MovePolicy

    queue = Reviews::PendingPhotos.new.call(move: @move).value!
    rows = queue.photos.includes(box: :room, image_attachment: :blob).limit(CAP + 1).to_a
    over_cap = rows.size > CAP
    rows = rows.first(CAP)
    leftover_item = rows.any? ? nil : @move.items.unreviewed.ordered.first
    return redirect_to(move_item_path(@move, leftover_item, **QUEUE_ORIGIN)) if continue_to?(leftover_item)

    render Views::ReviewQueues::Show.new(
      move: @move, media: rows,
      # One grouped query, restricted to the rendered photos; the relation
      # carries the co-location join, so badge counts match what opening the
      # photo will actually confirm.
      pending_counts: queue.items.where(source_media_id: rows.map(&:id))
                           .group(:source_media_id).count,
      over_cap: over_cap,
      # A loose item's Next (#1082) only arrives after reviewing, so it is
      # "caught up" even on a Move whose loose items never had a photo.
      had_reviewable: rows.any? || queue_continuation? || reviewable_photos_exist?,
      # Unreviewed items the photo walk can NOT resolve (photo-less, or moved
      # away from their photo's box — resolved on the item page instead, #146).
      # The caught-up empty state must not claim "everything reviewed" while
      # the entry-point badges still count them.
      leftover_unreviewed: rows.any? ? 0 : @move.items.unreviewed.count,
      # The caught-up state's way forward (#1077): with no photo left, every
      # pending item is loose, so open the oldest — the same order the box
      # entry's loose_item uses (#1061/#1070).
      leftover_item: leftover_item,
      editable: editable_move?
    )
  end

  private

  # A loose item's Next step (#1082) re-enters the queue tagged
  # `from=review_queue`: an editor goes straight on to the next loose item
  # rather than stopping at the caught-up state; with none left (or a photo
  # pending again) the queue renders as usual.

  #: (untyped leftover_item) -> bool
  def continue_to?(leftover_item) = !leftover_item.nil? && queue_continuation?

  #: () -> bool
  def queue_continuation? = params[:from] == QUEUE_ORIGIN[:from] && editable_move?

  # Splits the empty state: "all caught up" (the Move HAS review-walkable
  # photos, none pending) vs "no photos yet" (nothing ever produced an item).

  #: () -> bool
  def reviewable_photos_exist?
    @move.media.ready.not_generated
         .exists?(id: @move.items.where.not(source_media_id: nil).select(:source_media_id))
  end
end
