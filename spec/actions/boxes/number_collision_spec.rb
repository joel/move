require "rails_helper"

# #1085 — box numbers were unique only as exact strings, while every label/sort
# surface uses the integer value. "007" beside "7" printed two #007 labels.
RSpec.describe "Box number collisions (#1085)" do # rubocop:disable RSpec/DescribeClass -- covers two actions
  let(:creator) { create(:user) }
  let(:move) { create(:move, created_by: creator) }
  let(:message) { "Number matches Box 007, which already exists in this Move" }

  describe Boxes::Create do
    it "rejects \"007\" when Box 7 exists, with a clear number error" do
      create(:box, move:, number: "7")

      result = described_class.new.call(move:, params: { number: "007" }, creator:)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(move.boxes.count).to eq(1)
    end

    it "rolls back a room the name created when the number collides" do
      create(:box, move:, number: "7")

      expect do
        described_class.new.call(move:, params: { number: "07", room_name: "Attic" }, creator:)
      end.not_to change(move.rooms, :count)
    end

    it "ignores a soft-deleted box with the same integer value" do
      discarded = create(:box, move:, number: "1")
      Boxes::Delete.new.call(box: discarded, actor: creator)

      result = described_class.new.call(move:, params: { number: "01" }, creator:)

      expect(result).to be_success
      expect(result.value!.number).to eq("01")
    end

    it "leaves a non-integer number to the model validation" do
      result = described_class.new.call(move:, params: { number: "A1" }, creator:)

      expect(result).to be_failure
      expect(result.failure.details[:number].pluck(:error)).not_to include(:duplicate_value)
    end
  end

  describe Boxes::Update do
    it "rejects renaming a box to \"007\" when Box 7 exists" do
      create(:box, move:, number: "7")
      other = create(:box, move:, number: "8")

      result = described_class.new.call(box: other, params: { number: "007" }, editor: creator)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(other.reload.number).to eq("8")
    end

    it "lets a box re-pad its own number" do
      box = create(:box, move:, number: "7")

      result = described_class.new.call(box:, params: { number: "007" }, editor: creator)

      expect(result).to be_success
      expect(box.reload.number).to eq("007")
    end

    it "does not re-check an unchanged number on an existing collision" do
      create(:box, move:, number: "7")
      legacy = create(:box, move:, number: "007")

      result = described_class.new.call(box: legacy, params: { number: "007", weight_kg: 4 }, editor: creator)

      expect(result).to be_success
      expect(legacy.reload.weight_kg).to eq(4)
    end
  end
end
