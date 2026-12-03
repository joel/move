# frozen_string_literal: true

# Lookbook scenarios for Components::BoxCard — the Boxes home grid card. Unsaved
# records; `id` set so the card's box link resolves.
class BoxCardPreview < Lookbook::Preview
  def packing
    render Components::BoxCard.new(box: box("packing"), item_count: 4)
  end

  def sealed
    render Components::BoxCard.new(box: box("sealed"), item_count: 12)
  end

  # #1029: the bar fills by unpacked / total items while the box is unpacked.
  def unpacking_progress
    render Components::BoxCard.new(box: box("unpacking"), item_count: 7, unpack_count: [3, 10])
  end

  def unpacked
    render Components::BoxCard.new(box: box("unpacked"), item_count: 0)
  end

  private

  def box(status)
    Box.new(id: SecureRandom.uuid, move_id: SecureRandom.uuid, number: "7", status:,
            length_cm: 40, width_cm: 30, height_cm: 30)
  end
end
