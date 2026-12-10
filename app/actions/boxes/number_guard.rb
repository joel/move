# frozen_string_literal: true

module Boxes
  # Shared by Boxes::Create and Boxes::Update (#1085): a box number is unique by
  # its INTEGER value, not its string. Labels print `Box.pad_number` and lists
  # sort by `number::bigint`, so "7" and "007" would print two identical #007
  # QR labels; the model's string-uniqueness validator can't see that.
  #
  # `guard_number!` first normalises an integer number to its canonical form
  # ("007" → "7"); every surface already displays the padded "Box 007". It
  # then checks the value against every OTHER box in the Move, soft-deleted
  # ones included: a discarded box keeps its number reserved (as the string
  # validator and Create#next_number already do), so restoring it can never
  # bring back a duplicate. Non-integer input is left untouched for the model's
  # numericality validation.
  #
  # The guard reads every integer the model's numericality accepts (#1091): an
  # optional leading "+" is dropped too ("+7" → "7"), so a sign can't slip a
  # second #007 past the check. A "-" is left for the model to reject.
  #
  # Call it inside the action's persistence transaction: it takes the Move row
  # lock first (PARENT_ROW_LOCK, Move → Box order), so concurrent creates and
  # renumbers in one Move serialize and can't both pass the check. Create takes
  # the same lock earlier, before picking the next number. RAISES
  # ActiveRecord::RecordInvalid with a :number error on a collision, so the
  # caller's existing RecordInvalid rescue turns it into Failure(errors).
  module NumberGuard
    CANONICAL_INPUT = /\A\+?\d+\z/

    private

    #: (untyped box) -> void
    def guard_number!(box)
      value = integer_number(box.number)
      return if value.nil?

      box.number = value.to_s
      # A re-pad of the box's own number ("7" → "007") normalises back to the
      # stored value: nothing changes, so there is nothing to check.
      return unless box.number_changed?

      lock_move_numbering(box.move_id)
      return unless number_taken?(box, value)

      box.errors.add(:number, :duplicate_value, label: Box.pad_number(value))
      raise ActiveRecord::RecordInvalid, box
    end

    # nil for a blank, non-digit, negative or out-of-range number: the model's
    # numericality validation reports those, and neither the normalisation
    # nor the bigint cast below may touch them.

    #: (untyped number) -> Integer?
    def integer_number(number)
      return unless number.to_s.match?(CANONICAL_INPUT)

      value = number.to_s.to_i
      value if value.between?(1, Box::MAX_NUMBER)
    end

    #: (untyped move_id) -> void
    def lock_move_numbering(move_id)
      Move.unscoped.where(id: move_id).lock(BaseAction::PARENT_ROW_LOCK).pick(:id)
    end

    #: (untyped box, Integer value) -> bool
    def number_taken?(box, value)
      Box.with_discarded.where(move_id: box.move_id).where.not(id: box.id)
         .exists?(["number::bigint = ?", value])
    end
  end
end
