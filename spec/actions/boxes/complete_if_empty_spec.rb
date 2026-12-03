# frozen_string_literal: true

require "rails_helper"

RSpec.describe Boxes::CompleteIfEmpty do
  let(:actor) { create(:user) }
  let(:move) { create(:move, created_by: actor) }

  it "completes an emptied unpacking box with exactly one box.status_changed" do
    box = create(:box, :with_room, move:, status: "unpacking")
    create(:item, move:, box:, presence_state: "removed")

    allow(Rails.event).to receive(:notify)
    result = described_class.new.call(box:, actor:)

    aggregate_failures do
      expect(result.value!).to eq(box)
      expect(box.reload.status).to eq("unpacked")
      expect(Rails.event).to have_received(:notify)
        .with("box.status_changed", hash_including(to: "unpacked")).once
    end
  end

  it "reports not-applicable while items remain in the box" do
    box = create(:box, :with_room, move:, status: "unpacking")
    create(:item, move:, box:, presence_state: "in_box")

    allow(Rails.event).to receive(:notify)
    result = described_class.new.call(box:, actor:)

    aggregate_failures do
      expect(result.value!).to be_nil
      expect(box.reload.status).to eq("unpacking")
      expect(Rails.event).not_to have_received(:notify)
    end
  end

  it "no-ops on every non-unpacking phase, including already-unpacked" do
    %w[packing sealed in_transit unpacked].each do |status|
      box = create(:box, :with_room, move:, status: status)

      result = described_class.new.call(box:, actor:)

      expect(result.value!).to be_nil
      expect(box.reload.status).to eq(status)
    end
  end

  it "is not blocked by a discarded straggler (kept default scope)" do
    box = create(:box, :with_room, move:, status: "unpacking")
    create(:item, move:, box:, presence_state: "removed")
    create(:item, move:, box:, presence_state: "in_box").discard!

    expect(described_class.new.call(box:, actor:).value!).to eq(box)
    expect(box.reload.status).to eq("unpacked")
  end

  it "never completes a box a concurrent delete discarded (#757 Codex R4)" do
    box = create(:box, :with_room, move:, status: "unpacking")
    Box.where(id: box.id).update_all(discarded_at: Time.current) # rubocop:disable Rails/SkipsModelValidations

    result = described_class.new.call(box:, actor:) # in-memory `box` is stale/kept

    aggregate_failures do
      expect(result.value!).to be_nil
      expect(Box.with_discarded.find(box.id).status).to eq("unpacking")
    end
  end

  it "locks FOR UPDATE so no item can be moved/created INTO the box mid-check (#757 Codex R10)" do
    box = create(:box, :with_room, move:, status: "unpacking")

    locks = box_locks_taken(mode: /FOR UPDATE\b/) { described_class.new.call(box:, actor:) }

    # FOR UPDATE (not NO KEY UPDATE) conflicts with the FK KEY SHARE an incoming item write takes.
    expect(locks).to include(box.id)
  end

  it ".completed_box folds not-applicable AND failures to nil (secondary-mutation form, #756 R4)" do
    aggregate_failures do
      packing = create(:box, :with_room, move:, status: "packing")
      expect(described_class.completed_box(box: packing, actor:)).to be_nil

      archived = create(:move, :archived, created_by: actor)
      archived_box = create(:box, :with_room, move: archived, status: "unpacking")
      expect(described_class.completed_box(box: archived_box, actor:)).to be_nil

      empty = create(:box, :with_room, move:, status: "unpacking")
      expect(described_class.completed_box(box: empty, actor:)).to eq(empty)
    end
  end

  it "passes a TransitionStatus failure through (archived move)" do
    archived = create(:move, :archived, created_by: actor)
    box = create(:box, :with_room, move: archived, status: "unpacking")

    result = described_class.new.call(box:, actor:)

    expect(result).to eq(Dry::Monads::Failure(:move_archived))
    expect(box.reload.status).to eq("unpacking")
  end

  # #1031: CompleteIfEmpty calls TransitionStatus inside its own FOR UPDATE
  # box lock, so the emit must wait for that outer transaction to commit.
  # Under transactional fixtures only the fixture wrapper is open then
  # (depth 1); an emit inside the box lock runs at depth 2.
  it "emits box.status_changed only after the box-locked completion commits (#1031)" do
    box = create(:box, :with_room, move:, status: "unpacking")
    create(:item, move:, box:, presence_state: "removed")
    depths = [] #: Array[Integer]
    allow(Rails.event).to receive(:notify).and_wrap_original do |original, name, *args, **kwargs|
      depths << ActiveRecord::Base.connection.open_transactions if name == "box.status_changed"
      original.call(name, *args, **kwargs)
    end

    described_class.new.call(box:, actor:)

    expect(depths).to eq([1])
  end
end
