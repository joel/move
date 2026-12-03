# frozen_string_literal: true

module Boxes
  # Completes a box (unpacking -> unpacked) once its last in-box item has been
  # marked unpacked (#755) — every unpack surface calls this after its item
  # write commits, so ticking the final item lands on the celebration instead
  # of leaving an emptied box in `unpacking`. Deliberately NOT called from the
  # review walk's mis-detection removal (packing-phase cleanup), and never on
  # reopen — an emptied box a user reopens stays `unpacking` until they act.
  class CompleteIfEmpty < BaseAction
    # Runs AFTER the item transaction commits, in its own box lock — never
    # while holding an item lock (the #739 R2 ordering: TransitionStatus's
    # unpacked-cascade writes item rows inside the box transaction, so holding
    # item + box locks at once can form a cycle). The guards re-read under the
    # lock, so two concurrent last-item removals serialize here and exactly
    # one transition (and box.status_changed) fires — the loser re-reads
    # `unpacked` and no-ops. `box.items` deliberately (not authorized_scope —
    # completion is a domain fact, not a policy view); Item's kept
    # default_scope keeps a discarded straggler from blocking completion.
    # Emits nothing itself (TransitionStatus emits box.status_changed,
    # deferred until this box-locked transaction commits — #1031; its
    # ensure_writable also re-fences archived Moves, so no guard leads here —
    # the not-applicable path writes nothing).
    # Returns Success(box) when this call completed the box, else Success(nil).

    #: (box: untyped, actor: untyped) -> Dry::Monads::Result[untyped, untyped]
    def call(box:, actor:)
      # FOR UPDATE on purpose: the ONE parent lock that must also exclude FK
      # writers (#757 Codex R10). The emptiness check must still hold when
      # TransitionStatus's cascade runs; under NO KEY UPDATE, a move or create
      # INTO the box (FOR KEY SHARE) could commit in between, and the cascade
      # would sweep the newcomer to `removed`. It cannot form the R8 deadlock:
      # it proceeds only when the box has no in_box rows, and FOR UPDATE
      # stops new ones arriving, so it never waits on a child row while
      # holding the box.
      box.with_lock("FOR UPDATE") do
        # The lock's re-read is unscoped: a box a concurrent Boxes::Delete
        # discarded is no longer anyone's to complete (#757 Codex R4).
        return Success(nil) if box.discarded?
        return Success(nil) unless box.unpacking? && box.items.in_box.none?

        case TransitionStatus.new.call(box: box, to: "unpacked", actor: actor)
        in Dry::Monads::Success(_) then Success(box)
        in Dry::Monads::Failure => failure then failure
        end
      end
    end

    # The secondary-mutation form (#756 R4): the caller's primary item write
    # is already committed and its event fired, so a completion Failure (an
    # archived-Move race — the only reachable one) must never convert that
    # operation into an error; the next unpack self-heals. Returns the Box
    # when this call completed it, else nil (Success(nil) and Failure fold).

    #: (box: untyped, actor: untyped) -> untyped
    def self.completed_box(box:, actor:)
      case new.call(box: box, actor: actor)
      in Dry::Monads::Success(completed) then completed
      else nil
      end
    end
  end
end
