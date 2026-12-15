# frozen_string_literal: true

# C2 — Per-photo review. Walks a box's photos one screen at a time; each screen
# lists every item detected in that photo as an editable field. Items are edited
# inline (rename auto-saves on blur), removed (×), or added by hand. Reviewing is
# explicit (#660, superseding the #143 reviewed-when-shown model): "Mark as
# Reviewed" confirms the photo's items (Reviews::MarkPhotoReviewed) and advances;
# "Ignore" advances without changing state. Runs inside an Organization tenant
# schema. Thin: authorize, call the action, render/redirect.
class ReviewsController < MoveScopedController
  include FindListPinnable
  include ReviewPhotoMoveResponses
  include ReviewItemListing
  include ReviewConflictResponses

  # Captures::Retake failures with their own flash (retake_error).
  RETAKE_ERRORS = %i[no_file recognition_in_flight rescan_wrong_phase image_too_large unsupported_image
                     enqueue_failed rescan_failed].freeze

  # ?queue=move flips the photo screen into the Move-wide review-queue walk
  # (#654): Next crosses box boundaries, advancing strictly forward in capture
  # order through photos still holding an unreviewed co-located item, and Finish
  # returns to the queue page. Only this exact value activates it; every mutation
  # redirect threads it through so the walk survives the no-JS HTML fallbacks.
  QUEUE_PARAM = "move"

  before_action :set_box
  before_action :set_media,
                only: %i[photo mark_reviewed rename_item remove_item add_item move_photo delete_photo retake_photo
                         dismiss_conflict keep_both_conflict]
  before_action :set_item, only: %i[rename_item remove_item]
  before_action :set_suggestion, only: %i[dismiss_conflict keep_both_conflict]
  before_action :require_writable_move!,
                only: %i[mark_reviewed rename_item remove_item add_item move_photo delete_photo retake_photo
                         dismiss_conflict keep_both_conflict]

  # GET /moves/:move_id/boxes/:box_id/review
  # Enter at the first photo that still has *unreviewed* items (resuming a
  # partially-reviewed box must not land on an already-confirmed photo). With
  # nothing pending on the photos, a pending item the walk can't reach (#375 —
  # photo-less, or moved in from another box) goes to its detail page to be
  # confirmed, edited or removed. Then the first photo, then the box.

  #: () -> untyped
  def index
    media = first_unreviewed_media
    return redirect_to(loose_item_path, **loose_item_flash) if !media && loose_item

    # A review-walk continuation (#1078, the loose item's Next) ends at the box
    # once nothing is pending, rather than reopening an already-reviewed photo.
    media ||= review_media.first unless params[:from] == Components::Items::BackLink::REVIEW
    return redirect_to(move_box_path(@move, @box), notice: t("reviews.flash.nothing")) unless media

    redirect_to move_box_review_photo_path(@move, @box, media)
  end

  # GET /moves/:move_id/boxes/:box_id/review/photo/:media_id
  # Side-effect-free (#660): confirming is explicit via #mark_reviewed, so opening
  # (or hover-prefetching) a photo changes nothing — review links prefetch freely
  # again (#661).

  #: () -> untyped
  def photo
    return render_queue_photo if queue_mode?

    walk = review_media
    next_media = next_after(@media, walk)
    render Views::Reviews::Photo.new(
      move: @move, box: @box, media: @media, items: photo_items(@media), conflicts: conflict_suggestions,
      position: position_of(@media, walk), total: walk.size,
      next_media: next_media, editable: editable_move?,
      move_boxes: other_boxes, pending_review: pending_review?, pinnable: pinnable?,
      pinned_item_ids: pinned_item_ids, advance_href: advance_href_for(next_media), mark_href: mark_href,
      # The nav arrows (#699) walk the same stable list positionally — prev
      # reaches already-marked photos; nil at a boundary disables the arrow.
      prev_href: nav_href_for(prev_before(@media, walk)),
      next_href: nav_href_for(next_media)
    )
  end

  # POST .../review/photo/:media_id/mark_reviewed — explicitly confirm this
  # photo's unreviewed items (#660), then advance the walk. No success toast —
  # advancing is the feedback, and the badge/queue counts dropping tell the story.

  #: () -> untyped
  def mark_reviewed
    case Reviews::MarkPhotoReviewed.new.call(media: @media, actor: current_user)
    in Dry::Monads::Success(_)
      redirect_to after_mark_path, **after_mark_flash
    in Dry::Monads::Failure(_)
      redirect_to move_box_review_photo_path(@move, @box, @media, **queue_query),
                  alert: t("reviews.flash.mark_failed")
    end
  end

  # PATCH .../review/photo/:media_id/items/:id/rename — live auto-save (blur).
  # Name-only; on success it echoes the canonical { name, version } (the inline
  # editor stays put) so a row re-rendered from an older snapshot — an add's list
  # replacement racing this PATCH — can re-sync to it (#692). 422 on a rejected
  # name so the client can revert instead of showing a phantom save (#147).

  #: () -> untyped
  def rename_item
    # Pass the raw scalar (not params.expect, which 400s on a blank value) so a
    # rejected name flows through Items::Rename to a consistent 422.
    case Items::Rename.new.call(item: @item, name: NulBytes.strip(params[:name].to_s), editor: current_user)
    in Dry::Monads::Success(item)
      render json: { name: item.name, version: Components::Reviews::ItemRow.version(item) }
    in Dry::Monads::Failure(_)
      head :unprocessable_content
    end
  end

  # PATCH .../review/photo/:media_id/items/:id/remove — drop a wrong detection.
  # Streams the row out (no reload); flips to the empty state on the last item.
  # No toast — the row vanishing is the feedback, and corrections come in bursts.

  #: () -> untyped
  def remove_item
    # The review walk removes a mis-detected item *during packing* — a distinct use
    # case from destination-side unpacking, so it bypasses MarkRemoved's phase guard.
    Items::MarkRemoved.new.call(item: @item, actor: current_user, allow_any_phase: true)
    items = photo_items(@media).to_a
    streams = [turbo_stream.remove(Components::Reviews::ItemRow.dom_id(@item))]
    streams << review_list_stream(items) if items.empty?
    respond_with_streams(streams, redirect: move_box_review_photo_path(@move, @box, @media, **queue_query))
  end

  # POST .../review/photo/:media_id/items — add a missed item to this photo. Streams
  # the new row in (highlighted + scrolled into view) with a confirmation toast
  # (UX rule #1); HTML clients still redirect.

  #: () -> untyped
  def add_item
    result = Items::CreateManual.new.call(
      box: @box, params: { name: NulBytes.strip(params.dig(:item, :name)) }, creator: current_user, source_media: @media
    )

    case result
    in Dry::Monads::Success(item)
      add_item_success(item)
    in Dry::Monads::Failure(_)
      # Non-2xx so the reset-form controller leaves the typed name intact for a retry.
      respond_with_streams([], redirect: move_box_review_photo_path(@move, @box, @media, **queue_query),
                               toast: true, status: :unprocessable_content) do
        [:alert, t("reviews.flash.add_failed")]
      end
    end
  end

  # POST .../review/photo/:media_id/conflicts/:id/dismiss — "Same item" (#881):
  # the detection is the matched item already in the box; nothing is created.

  #: () -> untyped
  def dismiss_conflict
    case resolve_conflict(:same)
    in Dry::Monads::Success(item)
      conflict_resolved_response(t("reviews.flash.conflict_dismissed", name: item.name), item)
    in Dry::Monads::Failure(reason)
      conflict_refused_response(reason)
    end
  end

  # POST .../review/photo/:media_id/conflicts/:id/keep_both — "Keep both" (#881):
  # the box holds a second one, so add it (highlighted in the re-rendered list).

  #: () -> untyped
  def keep_both_conflict
    case resolve_conflict(:second)
    in Dry::Monads::Success(item)
      conflict_resolved_response(t("reviews.flash.conflict_kept_both", name: item.name), item, highlight_id: item.id)
    in Dry::Monads::Failure(reason)
      conflict_refused_response(reason)
    end
  end

  # PATCH .../review/photo/:media_id/move — move this photo (and its co-located
  # items) to another box in the same Move (#317). On success the photo now lives
  # in the target box, so redirect there (its review URL under @box would 404).

  #: () -> untyped
  def move_photo
    target = @move.boxes.find_by(id: params[:target_box_id])

    case Photos::Move.new.call(media: @media, target_box: target, mover: current_user)
    in Dry::Monads::Success({ source_box:, source_completed: })
      photo_moved_response(target, completed_source: source_completed ? source_box : nil)
    in Dry::Monads::Failure(:not_found | :box_changed)
      photo_move_lost_race
    in Dry::Monads::Failure(reason)
      photo_move_failed(reason)
    end
  end

  # DELETE .../review/photo/:media_id — delete this photo and every item it
  # sourced (Photos::Delete, packing only, soft + cascading). The page's subject is
  # gone, so redirect to the box like the box/item delete flows.

  #: () -> untyped
  def delete_photo
    case Photos::Delete.new.call(media: @media, actor: current_user)
    in Dry::Monads::Success(_media)
      # The page's subject is gone; in queue mode the queue page is "back".
      redirect_to (queue_mode? ? move_review_path(@move) : move_box_path(@move, @box)),
                  notice: t("reviews.flash.photo_deleted")
    in Dry::Monads::Failure(:wrong_phase | :recognition_in_flight => reason)
      redirect_to move_box_review_photo_path(@move, @box, @media, **queue_query),
                  alert: t("reviews.flash.photo_delete_#{reason}")
    in Dry::Monads::Failure(_)
      redirect_to move_box_review_photo_path(@move, @box, @media, **queue_query),
                  alert: t("reviews.flash.photo_delete_failed")
    end
  end

  # POST .../review/photo/:media_id/retake — replace this photo's image (recover a
  # corrupt master or swap a bad shot); any phase, optional AI re-scan (#577).

  #: () -> untyped
  def retake_photo
    result = Captures::Retake.new.call(
      media: @media, actor: current_user, file: params[:file],
      rerun_recognition: ActiveModel::Type::Boolean.new.cast(params[:rerun_recognition])
    )

    case result
    in Dry::Monads::Success(_media)
      redirect_to move_box_review_photo_path(@move, @box, @media, **queue_query),
                  notice: t("reviews.flash.photo_retaken")
    in Dry::Monads::Failure(:not_found)
      # A concurrent delete won the race (#933): the photo page would 404.
      redirect_to photo_gone_path, alert: t("reviews.flash.retake_errors.not_found")
    in Dry::Monads::Failure(reason)
      redirect_to move_box_review_photo_path(@move, @box, @media, **queue_query), alert: retake_error(reason)
    end
  end

  private

  # Queue mode (?queue=move): the same screen, but the walk set is the Move-wide
  # pending-photo queue. The current photo stays pending until explicitly marked
  # (#660), so next AND the "N more after this" count advance strictly FORWARD in
  # queue order (newest capture first, #687) for everyone — "head of the queue"
  # would ping-pong on an ignored photo, and counting the whole pending set would
  # contradict the Finish control at the end of a pass. Photos left behind
  # (ignored) resurface on the queue page after Finish.

  #: () -> untyped
  def render_queue_photo
    next_media = queue_next_media
    render Views::Reviews::Photo.new(
      move: @move, box: @box, media: @media, items: photo_items(@media), conflicts: conflict_suggestions,
      position: nil, total: nil, next_media: next_media,
      editable: editable_move?, move_boxes: other_boxes,
      queue: true, queue_remaining: forward_scope(pending_remaining).count,
      pending_review: pending_review?, pinnable: pinnable?, pinned_item_ids: pinned_item_ids,
      advance_href: advance_href_for(next_media), mark_href: mark_href,
      # The nav arrows (#699): prev = nearest NEWER still-pending photo — a
      # marked photo has left the pending set ("marked is done"), an ignored
      # one is reachable. Auto-advance and the count above stay strictly
      # forward (#660) — the arrows are pure navigation.
      prev_href: nav_href_for(queue_prev_media),
      next_href: nav_href_for(next_media)
    )
  end

  # Memoized: a queue render reads it three times (next, count, prev — #699);
  # forward_scope/backward_scope chain fresh .where relations off it, so the
  # memoized base is never mutated, and nothing changes the pending set within
  # one GET render.

  #: () -> untyped
  def pending_remaining
    @pending_remaining ||= Reviews::PendingPhotos.new.call(move: @move).value!.photos
  end

  # Row-value comparison so the tiebreak matches the queue's newest-first
  # (captured_at, id) DESC order exactly (#687): forward = strictly older than
  # the current photo; the strict < excludes the current photo whether or not
  # it is still pending.

  #: (untyped scope) -> untyped
  def forward_scope(scope)
    scope.where("(media.captured_at, media.id) < (?, ?)", @media.captured_at, @media.id)
  end

  #: () -> untyped
  def queue_next_media
    forward_scope(pending_remaining).first
  end

  # Backward mirror of forward_scope (#699): strictly NEWER than the current
  # photo; the strict > excludes the current photo whether or not it is still
  # pending.

  #: (untyped scope) -> untyped
  def backward_scope(scope)
    scope.where("(media.captured_at, media.id) > (?, ?)", @media.captured_at, @media.id)
  end

  # Nearest newer still-pending photo — the prev arrow's target. The pending
  # scope orders (captured_at, id) DESC, so nearest-newer is its LAST row:
  # `.last` reverses to ASC LIMIT 1 (the scope carries no LIMIT — the 300 cap
  # lives in ReviewQueuesController), keeping the queue order's single home in
  # Reviews::PendingPhotos, symmetric with queue_next_media's `.first`.

  #: () -> untyped
  def queue_prev_media = backward_scope(pending_remaining).last

  # Whether this photo still holds anything MarkPhotoReviewed would confirm —
  # exactly the action's scope. Editability gates separately (the component),
  # so this flag means what it says on read-only walks too.

  #: () -> bool
  def pending_review? = @box.items.unreviewed.exists?(source_media_id: @media.id)

  # Pure-navigation href for a walk photo — the shared grammar under both the
  # advance controls and the nav arrows (#699): queue mode crosses boxes to the
  # target's OWN box, threading ?queue=move. Nil at a walk boundary — the nav
  # arrows render that as a disabled arrow; only the advance controls add the
  # finish fallback below.

  #: (untyped media) -> String?
  def nav_href_for(media)
    return nil unless media

    move_box_review_photo_path(@move, queue_mode? ? media.box : @box, media, **queue_query)
  end

  # The single home of the walk's URL grammar (#660): where an advance lands —
  # the next photo via nav_href_for, else the finish target. The rendered
  # Ignore/Next link and the post-mark redirect both come through here so the
  # two can never drift.

  #: (untyped next_media) -> String
  def advance_href_for(next_media) = nav_href_for(next_media) || finish_href

  # Where the walk ends: the queue page in queue mode; in box mode the first
  # pending item no box photo backs (#1067 — the same item the entry routes to,
  # #1061), else the box page.

  #: () -> String
  def finish_href = queue_mode? ? move_review_path(@move) : (loose_item_path || move_box_path(@move, @box))

  # The loose item's page, tagged as a review-walk visit (#1078) so it offers
  # the Next step back to this box's review entry once the item is confirmed.

  #: () -> String?
  def loose_item_path = loose_item && move_item_path(@move, loose_item, from: Components::Items::BackLink::REVIEW)

  # The first unreviewed in-box item the photo walk can't reach (photo-less, or
  # moved in with a foreign source photo) — resolved on its detail page.

  #: () -> untyped
  def loose_item = @loose_item ||= @box.items.unreviewed_outside(review_media.map(&:id)).ordered.first

  # The loose-item alert asks the user to confirm or rename it; a viewer or an
  # archived Move gets the item page read-only, so tell them only why (#1069).

  #: () -> Hash[Symbol, String]
  def loose_item_flash = editable_move? ? { alert: t("reviews.flash.loose_item") } : { notice: t("reviews.flash.loose_item_read_only") }

  #: () -> String
  def mark_href = move_box_review_mark_reviewed_path(@move, @box, @media, **queue_query)

  # Post-mark landing: recompute next (in queue mode the current photo just left
  # the pending set) and reuse the shared URL grammar.

  #: () -> String
  def after_mark_path = advance_href_for(after_mark_next)

  #: () -> untyped
  def after_mark_next = queue_mode? ? queue_next_media : next_after(@media, review_media)

  # Landing on a loose item explains why (the entry's #1061 alert); otherwise
  # the walk's plain confirmation.

  #: () -> Hash[Symbol, String]
  def after_mark_flash
    return { alert: t("reviews.flash.loose_item") } if !queue_mode? && after_mark_next.nil? && loose_item

    { notice: t("reviews.flash.photo_marked") }
  end

  #: (untyped reason) -> String
  def retake_error(reason) = t("reviews.flash.retake_errors.#{RETAKE_ERRORS.include?(reason) ? reason : :failed}")

  # Stream the new item in by replacing the whole list (highlighting the new row)
  # plus a toast. We always replace — never append — because the append target
  # (#review-item-rows) is absent on a client that loaded the photo empty, and the
  # post-create DB count can't tell us that client's DOM state (a concurrent add or
  # a race would make the count > 1 yet the rows container still wouldn't exist
  # here, so Turbo would silently drop an append). The stable list wrapper always
  # exists, so a replace is robust regardless of how the page was first rendered.

  #: (untyped item) -> untyped
  def add_item_success(item)
    items = photo_items(@media).to_a
    respond_with_streams([review_list_stream(items, highlight_id: item.id)],
                         redirect: move_box_review_photo_path(@move, @box, @media, **queue_query), toast: true) do
      [:notice, t("reviews.flash.item_added", name: item.name)]
    end
  end

  # Boxes (other than this one) the photo can be moved to, numerically ordered — a
  # string `number` would sort lexically ("10" before "9"), the #283 trap.

  #: () -> untyped
  def other_boxes
    authorized_scope(@move.boxes).where.not(id: @box.id).order(Arel.sql("number::bigint"))
  end

  # Every photo in this box that ever produced an item (in-box OR removed), in
  # capture order — the stable walk for position / total / next. It deliberately
  # does NOT filter on in_box: removing the last detection from the current photo
  # must not drop it from the walk (that would make `next_after` return nil and
  # let the reviewer skip the remaining photos via "Finish"). The per-photo list
  # itself is still in-box only (see `photo_items`).

  #: () -> Array[untyped]
  def review_media
    @review_media ||= begin
      ids = @box.items.where.not(source_media_id: nil).distinct.pluck(:source_media_id)
      # not_generated: an AI-generated item image is not a recognised capture, so it
      # never enters the review walk (#416). The :id tiebreak makes the walk a
      # TOTAL order — same-microsecond captures would otherwise sort
      # nondeterministically per query, which prev/next (#699) would round-trip
      # into visible ping-pong (the queue walk's order has the same tiebreak).
      @box.media.not_generated.where(id: ids).order(:captured_at, :created_at, :id).to_a
    end
  end

  # The first photo (in walk order) that still holds an unreviewed item — where
  # the entry should drop the user when resuming a partially-reviewed box.

  #: () -> untyped
  def first_unreviewed_media
    ids = @box.items.unreviewed
              .where.not(source_media_id: nil).distinct.pluck(:source_media_id)
    return nil if ids.empty?

    review_media.find { |m| ids.include?(m.id) }
  end

  # The one identity rule for locating a photo in the walk — position, next
  # and prev all derive from it, so they can never disagree.

  #: (untyped media, Array[untyped] walk) -> Integer?
  def walk_index(media, walk)
    walk.index { |m| m.id == media.id }
  end

  #: (untyped media, Array[untyped] walk) -> Integer
  def position_of(media, walk)
    (walk_index(media, walk) || 0) + 1
  end

  #: (untyped media, Array[untyped] walk) -> untyped
  def next_after(media, walk)
    idx = walk_index(media, walk)
    idx && walk[idx + 1]
  end

  # Positional prev on the same stable walk (#699) — so prev reaches
  # already-marked photos too. The positive? guard is load-bearing: walk[-1]
  # would wrap the first photo's prev around to the end of the walk.

  #: (untyped media, Array[untyped] walk) -> untyped
  def prev_before(media, walk)
    idx = walk_index(media, walk)
    idx&.positive? ? walk[idx - 1] : nil
  end

  #: () -> untyped
  def set_box
    @box = authorized_scope(@move.boxes).find(params.expect(:box_id))
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  # Media / items are reached through the already-authorized box, so box scoping
  # is the tenant boundary (no separate media policy needed).

  #: () -> untyped
  def set_media
    @media = @box.media.find(params.expect(:media_id))
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  #: () -> untyped
  def set_item
    @item = @box.items.find(params.expect(:id))
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  # Reached through the already-authorized box and photo (the tenant boundary).

  #: () -> untyped
  def set_suggestion
    @suggestion = RecognitionSuggestion.where(box_id: @box.id, media_id: @media.id).find(params.expect(:id))
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  # Archived-Move redirect target (require_writable_move!) — back to the box,
  # or to the queue page when the walk was entered from it.

  #: () -> String
  def read_only_redirect_path
    queue_mode? ? move_review_path(@move) : move_box_path(@move, @box)
  end
end
