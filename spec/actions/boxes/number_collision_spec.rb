require "rails_helper"

# #1085 — box numbers were unique only as exact strings, while every label/sort
# surface uses the integer value. "007" beside "7" printed two #007 labels.
# Numbers are now stored canonically ("007" → "7") and unique by integer value
# across every box in the Move, soft-deleted ones included.
RSpec.describe "Box number collisions (#1085)" do # rubocop:disable RSpec/DescribeClass -- covers two actions
  let(:creator) { create(:user) }
  let(:move) { create(:move, created_by: creator) }
  let(:message) { "Number #{I18n.t("activerecord.errors.models.box.attributes.number.duplicate_value", label: "007")}" }

  def discard(box)
    Boxes::Delete.new.call(box:, actor: creator)
  end

  describe Boxes::Create do
    it "rejects \"007\" when Box 7 exists, with a clear number error" do
      create(:box, move:, number: "7")

      result = described_class.new.call(move:, params: { number: "007" }, creator:)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(move.boxes.count).to eq(1)
    end

    it "rejects \"007\" when a soft-deleted Box 7 exists" do
      discard(create(:box, move:, number: "7"))

      result = described_class.new.call(move:, params: { number: "007" }, creator:)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(Box.with_discarded.where(move:).count).to eq(1)
    end

    it "stores \"007\" as \"7\" when no Box 7 exists, still labelled 007" do
      box = described_class.new.call(move:, params: { number: "007" }, creator:).value!

      expect(box.reload.number).to eq("7")
      expect(box.padded_number).to eq("007")
    end

    it "rolls back a room the name created when the number collides" do
      create(:box, move:, number: "7")

      expect do
        described_class.new.call(move:, params: { number: "07", room_name: "Attic" }, creator:)
      end.not_to change(move.rooms, :count)
    end

    # #1091 — the model's numericality accepted a sign ("+7"), the guard only
    # saw plain digits, so "+7" was stored beside "7" and printed a second #007.
    it "rejects \"+7\" when Box 7 exists" do
      create(:box, move:, number: "7")

      result = described_class.new.call(move:, params: { number: "+7" }, creator:)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(move.boxes.count).to eq(1)
    end

    it "stores \"+7\" as \"7\" when no Box 7 exists" do
      box = described_class.new.call(move:, params: { number: "+7" }, creator:).value!

      expect(box.reload.number).to eq("7")
    end

    it "still rejects \"-7\"" do
      result = described_class.new.call(move:, params: { number: "-7" }, creator:)

      expect(result).to be_failure
      expect(result.failure[:number]).to be_present
    end

    it "leaves a non-integer number untouched for the model validation" do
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

    it "rejects renaming a box to \"007\" when a soft-deleted Box 7 exists" do
      discard(create(:box, move:, number: "7"))
      other = create(:box, move:, number: "8")

      result = described_class.new.call(box: other, params: { number: "007" }, editor: creator)

      expect(result).to be_failure
      expect(other.reload.number).to eq("8")
    end

    it "rejects renaming a box to \"+7\" when Box 7 exists (#1091)" do
      create(:box, move:, number: "7")
      other = create(:box, move:, number: "8")

      result = described_class.new.call(box: other, params: { number: "+7" }, editor: creator)

      expect(result).to be_failure
      expect(result.failure.full_messages_for(:number)).to eq([message])
      expect(other.reload.number).to eq("8")
    end

    it "normalises a renumber to its canonical form" do
      box = create(:box, move:, number: "8")

      result = described_class.new.call(box:, params: { number: "012" }, editor: creator)

      expect(result).to be_success
      expect(box.reload.number).to eq("12")
    end

    it "treats re-padding a box's own number as a no-op, not a duplicate of itself" do
      box = create(:box, move:, number: "7")

      result = described_class.new.call(box:, params: { number: "007" }, editor: creator)

      expect(result).to be_success
      expect(box.saved_change_to_number?).to be(false)
      expect(box.reload.number).to eq("7")
    end

    it "neither re-checks nor normalises an unchanged legacy number" do
      create(:box, move:, number: "7")
      legacy = create(:box, move:, number: "007")

      result = described_class.new.call(box: legacy, params: { number: "007", weight_kg: 4 }, editor: creator)

      expect(result).to be_success
      expect(legacy.reload).to have_attributes(number: "007", weight_kg: 4)
    end
  end
end
