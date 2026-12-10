# frozen_string_literal: true

module Boxes
  # Shared by Boxes::Create and Boxes::Update (#1085): a box number is unique by
  # its INTEGER value, not its string. Labels print `Box.pad_number` and lists
  # sort by `number::bigint`, so "7" and "007" would print two identical #007
  # QR labels; the model's string-uniqueness validator can't see that.
  #
  # Call `guard_number!` inside the action's persistence transaction. It takes
  # the Move row lock first (PARENT_ROW_LOCK, Move → Box order), so two
  # concurrent creates/renumbers in one Move serialize here and can't both pass
  # the check. Only kept boxes count (the default scope): a soft-deleted box's
  # exact string stays reserved by the model validator, nothing more.
  #
  # RAISES ActiveRecord::RecordInvalid with a :number error on a collision, so
  # the caller's existing RecordInvalid rescue turns it into Failure(errors).
  module NumberGuard
    private

    #: (untyped box) -> void
    def guard_number!(box)
      value = integer_number(box.number)
      return if value.nil?

      lock_move_numbering(box.move_id)
      return unless number_taken?(box, value)

      box.errors.add(:number, :duplicate_value, label: Box.pad_number(value))
      raise ActiveRecord::RecordInvalid, box
    end

    # nil for a blank, non-integer or out-of-range number — the model's
    # numericality validation reports those, and the bigint cast below must
    # never see them.

    #: (untyped number) -> Integer?
    def integer_number(number)
      value = Integer(number.to_s, 10, exception: false)
      value if value&.between?(1, Box::MAX_NUMBER)
    end

    #: (untyped move_id) -> void
    def lock_move_numbering(move_id)
      Move.unscoped.where(id: move_id).lock(BaseAction::PARENT_ROW_LOCK).pick(:id)
    end

    #: (untyped box, Integer value) -> bool
    def number_taken?(box, value)
      Box.where(move_id: box.move_id).where.not(id: box.id)
         .exists?(["number::bigint = ?", value])
    end
  end
end
