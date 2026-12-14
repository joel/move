# frozen_string_literal: true

require "rails_helper"

RSpec.describe NulBytes do
  it "removes every NUL byte from a string (#1105)" do
    expect(described_class.strip("\u0000La\u0000mp\u0000")).to eq("Lamp")
  end

  it "passes non-strings through unchanged" do
    expect([described_class.strip(7), described_class.strip(nil)]).to eq([7, nil])
  end

  it "strips every string value of a hash" do
    expect(described_class.strip_values(name: "Ket\u0000tle", box_number: 3))
      .to eq(name: "Kettle", box_number: 3)
  end
end
