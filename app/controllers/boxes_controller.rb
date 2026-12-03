# frozen_string_literal: true

# A2 — Boxes Home (index/new/create) and B1 — Box Detail & lifecycle
# (show/edit/update/transition). Runs inside an Organization tenant schema (the
# subdomain elevator switches Apartment first) and is scoped to one Move. Thin:
# authorize, call the action, pattern-match, render.
class BoxesController < MoveScopedController
  include FindListPinnable
  include BoxGridItems

  before_action :set_box,
                only: %i[show jump edit update transition set_fragile seal description_suggestion
                         destroy duplicate]
  # `seal` and `description_suggestion` can spend the Move's AI quota (they call
  # the configured vendor provider), so they need the same editing-role + writable
  # guard as the mutating actions — not just `set_box` — to keep viewers and
  # archived Moves out (defense in depth behind the already-hidden UI controls).
  before_action :require_writable_move!,
                only: %i[new create edit update transition set_fragile seal description_suggestion
                         destroy duplicate]

  # GET /moves/:move_id/boxes

  #: () -> untyped
  def index
    # Resolve the filter through the Move's own rooms so an unknown or malformed
    # room_id is treated as a cleared filter, never a stray query.
    selected_room = filter_room
    visible = authorized_scope(@move.boxes)
    scope = selected_room ? visible.where(room: selected_room) : visible

    render Views::Boxes::Index.new(
      move: @move,
      boxes: scope.includes(:room).sorted_by(sort_key),
      sort_key: sort_key,
      rooms: @move.rooms.holding_boxes(visible, keep: selected_room),
      summary: move_summary,
      selected_room_id: selected_room&.id,
      item_counts: @move.items.in_box.group(:box_id).count,
      unpack_counts: @move.items.where(box: visible.where(status: "unpacking")).unpack_counts_by_box,
      editable: editable_move?,
      highlight_box_id: flash[:highlight_box_id]
    )
  end

  # GET /moves/:move_id/boxes/:id

  #: () -> untyped
  def show
    # A just-added manual item's one-time highlight (#958, ItemsController#create).
    render box_show_view(highlight_item_id: flash[:highlight_item_id])
  end

  # GET /moves/:move_id/boxes/jump?id=N — the detail nav's jump select (#694).
  # `set_box` resolves the query-param id through the same authorized scope as
  # `show` (404 on a foreign or discarded id), so this is a pure redirect. Not
  # behind `require_writable_move!`: navigation is open to viewers.

  #: () -> untyped
  def jump
    redirect_to move_box_path(@move, @box)
  end

  # GET /moves/:move_id/boxes/new
  # Arriving from a room-filtered list (`?room_id=`) presets that room (#923,
  # ux rule 4) and carries the filter so create can return to it. An unknown
  # or foreign room_id resolves to nil — a plain, room-less form.

  #: () -> untyped
  def new
    render new_box_view(@move.boxes.new(room_name: filter_room&.name))
  end

  # GET /moves/:move_id/boxes/:id/edit

  #: () -> untyped
  def edit
    render Views::Boxes::Edit.new(
      move: @move, box: @box, rooms: @move.rooms.order(:name),
      # Exclude the box being edited from its own suggestions.
      dimension_presets: @move.boxes.where.not(id: @box.id).dimension_presets
    )
  end

  # POST /moves/:move_id/boxes

  #: () -> untyped
  def create
    result = Boxes::Create.new.call(
      move: @move, params: box_params.to_h.symbolize_keys, creator: current_user
    )

    case result
    in Dry::Monads::Success(box)
      redirect_to_index_showcasing(box, t(".created", number: box.number),
                                   room_id: (box.room_id if filter_room))
    in Dry::Monads::Failure(errors)
      box = @move.boxes.new(box_params)
      box.errors.merge!(errors) if errors.respond_to?(:each)
      render new_box_view(box), status: :unprocessable_content
    end
  end

  # POST /moves/:move_id/boxes/:id/duplicate
  # One-tap "next box of the same size" from the box card (#658): a fresh box
  # copying only the source's dimensions. Same landing UX as create — back on
  # the list with the View toast + the one-time card highlight.

  #: () -> untyped
  def duplicate
    case Boxes::Duplicate.new.call(box: @box, creator: current_user)
    in Dry::Monads::Success(box)
      redirect_to_index_showcasing(box, t(".created", number: box.number))
    in Dry::Monads::Failure
      redirect_to move_boxes_path(@move), alert: t(".failed")
    end
  end

  # PATCH /moves/:move_id/boxes/:id

  #: () -> untyped
  def update
    result = Boxes::Update.new.call(
      box: @box, params: box_params.to_h.symbolize_keys, editor: current_user
    )

    case result
    in Dry::Monads::Success(box)
      redirect_to move_box_path(@move, box), notice: t(".updated", number: box.number)
    in Dry::Monads::Failure(errors)
      @box.assign_attributes(box_params)
      @box.errors.merge!(errors) if errors.respond_to?(:each)
      render Views::Boxes::Edit.new(move: @move, box: @box, rooms: @move.rooms.order(:name),
                                    dimension_presets: @move.boxes.where.not(id: @box.id).dimension_presets),
             status: :unprocessable_content
    end
  end

  # PATCH /moves/:move_id/boxes/:id/transition
  # A lifecycle change re-renders the header bento in place (status chip, action
  # buttons, capture/unpacking visibility, contents) with a toast — no reload. The
  # seal-with-description modal form breaks out to `_top`, so it lands on the HTML
  # redirect below (a full visit, which also dismisses the native <dialog>); every
  # plain (non-modal) transition streams.

  #: () -> untyped
  def transition
    result = Boxes::TransitionStatus.new.call(
      box: @box, to: params[:to], actor: current_user, description: seal_description
    )

    case result
    in Dry::Monads::Success(box)
      # Re-stream the WHOLE detail (lazily — only on the Turbo path): a transition
      # to `unpacked` cascades the in-box items to removed, so the inventory and
      # gallery badges must refresh alongside the header, not just the action set.
      respond_with_streams(-> { [box_detail_stream] }, redirect: move_box_path(@move, box), toast: true) do
        [:notice, t(".transitioned", status: t("boxes.status.#{box.status}"))]
      end
    in Dry::Monads::Failure(:not_found)
      # Another member deleted the box after this request loaded it (#980):
      # there is no detail left to re-stream, so leave for the boxes home.
      redirect_to move_boxes_path(@move), alert: t(".deleted"), status: :see_other
    in Dry::Monads::Failure(reason)
      # A refusal usually means the page is stale (another member moved the box
      # on, #971): re-stream the detail from the reloaded row (box_detail_stream
      # reloads) so the status chip and action buttons snap to the real state
      # instead of inviting the same refused tap again.
      respond_with_streams(-> { [box_detail_stream] }, redirect: move_box_path(@move, @box),
                                                       toast: true, status: :unprocessable_content) do
        [:alert, transition_error(reason)]
      end
    end
  end

  # PATCH /moves/:move_id/boxes/:id/fragile

  #: () -> untyped
  def set_fragile
    result = Boxes::SetFragile.new.call(box: @box, fragile: params[:fragile], actor: current_user)

    case result
    in Dry::Monads::Success(box)
      # Re-stream the whole detail: the header carries the fragile chip and the
      # Manage sheet flips its toggle label, so both must refresh without a reload.
      respond_with_streams(-> { [box_detail_stream] }, redirect: move_box_path(@move, box), toast: true) do
        [:notice, t(box.fragile? ? ".marked_fragile" : ".unmarked_fragile")]
      end
    in Dry::Monads::Failure
      respond_with_streams([], redirect: move_box_path(@move, @box),
                               toast: true, status: :unprocessable_content) do
        [:alert, t(".fragile_failed")]
      end
    end
  end

  # DELETE /moves/:move_id/boxes/:id
  # Soft-deletes the box (cascading the discard to its items) and lands back on
  # the boxes home with a toast — the box and its items can be brought back
  # together from the activity feed (Boxes::Restore).

  #: () -> untyped
  def destroy
    case Boxes::Delete.new.call(box: @box, actor: current_user)
    in Dry::Monads::Success(box)
      redirect_to move_boxes_path(@move), notice: t(".deleted", number: box.number)
    in Dry::Monads::Failure
      redirect_to move_box_path(@move, @box), alert: t(".failed")
    end
  end

  # GET /moves/:move_id/boxes/:id/seal
  # The "describe before sealing" modal frame, with the contents description
  # auto-proposed (AI when configured, deterministic otherwise). Lazy-loaded by
  # the box-detail dialog so the suggestion only runs when the modal opens.

  #: () -> untyped
  def seal
    # Mirror Boxes::TransitionStatus#validate: a roomless box can't be sealed, so
    # don't render the modal or spend AI quota suggesting for a seal that'd fail.
    return head :unprocessable_content unless @box.packing? && @box.can_transition_to?("sealed") &&
                                              @box.room_id.present?

    render Views::Boxes::Seal.new(move: @move, box: @box, suggestion: suggest_description)
  end

  # GET /moves/:move_id/boxes/:id/description_suggestion
  # JSON { description: "…" } for the edit-form ✨ button (Stimulus fetch).

  #: () -> untyped
  def description_suggestion
    render json: { description: suggest_description }
  end

  private

  #: () -> String
  def suggest_description
    Boxes::SuggestDescription.new.call(box: @box).value_or("")
  end

  # Only the seal modal posts a description alongside the transition; other
  # transitions (and a stale UI) send none, leaving any existing value untouched.

  #: () -> untyped
  def seal_description
    params.dig(:box, :description) if params[:to].to_s == "sealed"
  end

  # Items the C2 review walk can act on: unreviewed (pending_review or
  # needs_correction) AND backed by a photo *in this box*. The walk (review_media)
  # Count of in-box items still awaiting review (any source photo). Drives the box
  # review badge's count + its green/tertiary state: the badge only goes green
  # ("All items reviewed") when this is zero, so a still-pending item whose source
  # photo is foreign/absent (not walkable from here) can't be mistaken for done —
  # it keeps the tertiary state even though the walk can't yet resolve it (the
  # photo-less / moved-in correction is itself resolved on C3, #146).

  #: (untyped items) -> Integer
  def unreviewed_count(items)
    items.unreviewed.count
  end

  # Orphaned photos whose latest recognition attempt is settled: a terminal run
  # (failed / true zero-detection), none in flight, and nothing to act on. Three
  # exclusions, all mirrored by RecoveriesController#orphaned?/#recovered?:
  #  - MOVE-wide item check (not box-scoped): Items::Move keeps source_media_id, so
  #    a box-scoped check would re-flag a photo once its item moves to another box.
  #    `with_discarded`: a soft-deleted item still counts, so deleting it doesn't
  #    re-surface a recovery tile that could re-source a duplicate (#198).
  #  - its LATEST run has a suggestion → recognition produced a result. A
  #    conflict-only run records suggestions but creates no item (no-overwrite);
  #    offering manual add there would recreate the very duplicate the conflict
  #    path avoids. Only the latest run counts (#899): a re-scan that failed or
  #    found nothing supersedes an older conflict, and conflict_media_ids (same
  #    "latest") no longer links the photo, so recovery must.
  #  - its LATEST run is still queued/processing → transient, stays a plain
  #    thumbnail (#162). Only the latest run counts (#904), the same rule as
  #    Media#recognition_in_flight? (#871): an older run left in flight (a lost
  #    job) is superseded by any newer run and must not dead-end the tile.
  # The per-record equivalent is Media#orphaned? && !Media#recognition_in_flight?
  # (the recovery flow); this is the set-based form for the gallery.

  #: () -> untyped
  def recoverable_media_ids
    item_media = @move.items.with_discarded.where.not(source_media_id: nil).select(:source_media_id)
    suggestion_media = RecognitionSuggestion.from_latest_runs_of(@box.media.select(:id)).select(:media_id)
    settled_media = RecognitionRun.latest_for(@box.media.select(:id))
                                  .where(status: RecognitionRun::TERMINAL).select(:media_id)
    @box.media
        .where.not(id: item_media)
        .where.not(id: suggestion_media)
        .where(id: settled_media)
        .pluck(:id)
  end

  # Photos whose LATEST run matched already-confirmed items instead of creating
  # its own (#872): a conflict still to settle, or one settled as "the same
  # item" (#881) — either way the run left suggestions but the photo sources no
  # item. recoverable_media_ids excludes them (they have suggestions), and they
  # aren't in the review walk (no item), so without this set the tile is a dead
  # end and the photo can't be retaken or deleted (#891). The item check is
  # MOVE-wide and `with_discarded`, as in recoverable_media_ids. One SQL query;
  # the matched item's current state doesn't matter — the photo still needs
  # managing.

  #: (untyped review_media_ids) -> untyped
  def conflict_media_ids(review_media_ids)
    photos = @box.media.not_generated
    photos.where.not(id: review_media_ids)
          .where.not(id: @move.items.with_discarded.where.not(source_media_id: nil).select(:source_media_id))
          .where(id: RecognitionSuggestion.from_latest_runs_of(photos.select(:id)).select(:media_id))
          .pluck(:id)
  end

  # Photos in this box whose every sourced item has been unpacked (presence
  # removed) — drives the gallery "Unpacked" badge during the destination-side
  # unpacking surface. SQL aggregate (HARD RULE — no Ruby grouping): group the
  # MOVE's kept items by their source photo, scoped to this box's photos, and keep
  # only photos with zero items still in_box. Move-wide (not @box.items) because an
  # item moved to another box keeps its source_media_id: a box-scoped count would
  # miss a still-packed sibling living in another box and badge the photo too early
  # (mirrors recoverable_media_ids' move-wide check). Empty before unpacking.

  #: () -> untyped
  def unpacked_media_ids
    return [] unless @box.unpacking? || @box.unpacked?

    @move.items
         .where(source_media_id: @box.media.select(:id))
         .group(:source_media_id)
         .having("COUNT(*) FILTER (WHERE presence_state = 'in_box') = 0")
         .pluck(:source_media_id)
  end

  # The #336 "make the new box unmissable" landing, shared by create and
  # duplicate: back on the list (default recency order → the new box is at the
  # top) with a "View" link in the toast + a one-time highlight on its card.
  # `room_id` keeps a room filter (#923): it is the new box's own room, so the
  # box is always inside the filtered list even if the user changed the room.

  #: (untyped box, String notice, ?room_id: untyped) -> untyped
  def redirect_to_index_showcasing(box, notice, room_id: nil)
    flash[:action_href] = move_box_path(@move, box)
    flash[:action_label] = t("boxes.index.view_box")
    flash[:highlight_box_id] = box.id
    redirect_to move_boxes_path(@move, room_id: room_id), notice: notice
  end

  #: () -> untyped
  def set_box
    @box = authorized_scope(@move.boxes).find(params.expect(:id))
  rescue ActiveRecord::RecordNotFound
    head :not_found
  end

  # The full B1 detail view with all its derived context — shared by `show` and
  # by `transition` (which re-streams it so a status change refreshes the header,
  # the inventory and the gallery badges together; a transition to `unpacked`
  # cascades the in-box items to removed).

  #: (?highlight_item_id: untyped) -> untyped
  def box_show_view(highlight_item_id: nil)
    scope = authorized_scope(@box.items)
    # Removed items ride along ONLY while unpacking — the in-place checklist
    # (#727) renders them as checked chips/cards. Every other status keeps the
    # in-box-only grid (an `unpacked` box stays the badge-only summary).
    scope = scope.in_box unless @box.unpacking?
    items = scope.ordered.to_a
    # Generated images are item images, not gallery photos — they render through
    # ItemCard, never as a photo card. Excluding them here makes a generated item
    # "standalone" (its source isn't a gallery photo), so it shows as an ItemCard
    # with its image + a working item-detail link, not an inert photo tile (#416).
    box_media_ids = @box.media.not_generated.ids
    # Preload source_media (+ blob) for ONLY the standalone foreign-source items —
    # those render their own thumbnail in an ItemCard (#416). Manual items have a
    # nil source (no query), and photo-backed items aren't standalone (never touch
    # it), so eager-loading the whole set would be wasted work Bullet rightly flags.
    foreign = items.select { |i| i.source_media_id && box_media_ids.exclude?(i.source_media_id) }
    preload_item_tiles(foreign)
    # The box's real-capture photos that produced an item — the review walk's
    # membership. not_generated excludes AI-generated item images (#416): they
    # never had a recognition run, so they must not be review-walkable nor flip
    # the box to an "all reviewed" state.
    review_media_ids = @box.media.not_generated
                           .where(id: @box.items.where.not(source_media_id: nil).select(:source_media_id))
                           .ids
    # The find-list pin renders while the box is physically shut (#747) —
    # gate + personal pin set from the shared FindListPinnable concern.
    Views::Boxes::Show.new(
      pinnable: pinnable?, pinned_item_ids: pinned_item_ids,
      move: @move, box: @box, items: items,
      # The detail nav's box-to-box walk (#694) — ordered [id, number] pairs,
      # recomputed on `transition` re-streams like the rest of this context.
      boxes: box_walk,
      # Gallery photos only (not_generated): generated images render via ItemCard.
      # Preload the blob so the grid's edge-transform URLs (which read blob.key)
      # don't N+1 the blob (#572).
      # ready: exclude captures still ingesting / failed (#545) — those show
      # (with status) only in the capture panel, never as an inert gallery tile.
      media: @box.media.ready.not_generated.includes(image_attachment: :blob).recent_first,
      editable: editable_move?, pending_count: unreviewed_count(scope),
      # Whether this box has at least one of ITS OWN photos that produced an item —
      # the per-photo review walk's membership (mirrors ReviewsController#review_media,
      # which intersects with @box.media so a moved-in item's foreign source photo
      # doesn't count). Drives the permanent review badge: shown whenever true,
      # green when nothing is pending, tertiary while items await review.
      reviewable: @box.media.exists?(id: review_media_ids),
      # Photos that produced an item (in-box OR removed) — the per-photo review
      # walk's membership; only these gallery photos link into review.
      reviewable_media_ids: review_media_ids,
      # Orphaned photos worth a recovery affordance (failed / zero-detection) —
      # these link to the recovery screen instead of being dead-end thumbnails.
      recoverable_media_ids: recoverable_media_ids,
      # Conflict-only photos (#891) — no item of their own, but the latest run
      # matched an item already confirmed. They link to their review page so
      # retake / rescan / delete stay reachable.
      conflict_media_ids: conflict_media_ids(review_media_ids),
      # Photos whose every sourced item has been unpacked — the gallery badges them.
      unpacked_media_ids: unpacked_media_ids,
      highlight_item_id: highlight_item_id
    )
  end

  # The numeric-order walk the detail nav renders (#694): ordered [id, number]
  # pairs. ORDER BY number::bigint, id — the :id append keeps equal casts in a
  # stable order, because `number` is unique per move only as a STRING ("01"
  # and "1" can coexist with equal casts; that tie is also why the nav derives
  # neighbours positionally from this list instead of `where("number::bigint
  # < ?")` — a strict comparison would skip the tied box from both directions).
  # One query feeds the arrows, the jump select and the neighbour derivation
  # (NeighbourNav), so they can never disagree; authorized_scope mirrors
  # set_box (policy + kept default_scope).

  #: () -> untyped
  def box_walk
    authorized_scope(@move.boxes).ordered.order(:id).pluck(:id, :number)
  end

  #: () -> untyped
  def box_detail_stream
    @box.reload
    turbo_stream.replace(Views::Boxes::Show::ID, view_context.render(box_show_view))
  end

  #: (untyped reason) -> untyped
  def transition_error(reason)
    case reason
    when :room_required then t("boxes.transition.room_required")
    when :invalid_transition then t("boxes.transition.invalid")
    else t("boxes.transition.failed")
    end
  end

  # The `?room_id=` filter resolved through the Move's own rooms, so an unknown,
  # malformed or foreign id is a cleared filter, never a stray query. Shared by
  # index, new and create (#923). Memoised, including a nil result.

  #: () -> untyped
  def filter_room
    return @filter_room if defined?(@filter_room)

    @filter_room = (@move.rooms.find_by(id: params[:room_id]) if params[:room_id].present?)
  end

  #: (untyped box) -> untyped
  def new_box_view(box)
    Views::Boxes::New.new(move: @move, box: box, rooms: @move.rooms.order(:name),
                          dimension_presets: @move.boxes.dimension_presets, filter_room_id: filter_room&.id)
  end

  # Permitted `?sort=` key for the Boxes list; defaults to "recent" (newest
  # first) so a freshly added box lands at the top (#336). Unknown values fall
  # back to the default rather than raising or reaching `order` directly.

  #: () -> String
  def sort_key
    @sort_key ||= Box::SORTS.key?(params[:sort]) ? params[:sort] : Box::DEFAULT_SORT
  end

  # Move-wide progress, independent of any room filter. Item / pending-review
  # aggregates land with Items in D5; they read as zero here.

  #: () -> Hash[Symbol, untyped]
  def move_summary
    boxes = @move.boxes
    {
      total: boxes.count,
      sealed: boxes.where.not(status: "packing").count,
      missing_dimensions: boxes.where(
        "length_cm IS NULL OR width_cm IS NULL OR height_cm IS NULL"
      ).count,
      pending_review: @move.items.unreviewed.count
    }
  end

  #: () -> untyped
  def box_params
    params.expect(box: %i[number room_name length_cm width_cm height_cm weight_kg description])
  end
end
