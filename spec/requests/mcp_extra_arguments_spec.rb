# frozen_string_literal: true

require "rails_helper"

# #1104 — AI clients often send speculative arguments a tool doesn't declare.
# The gem validates against input_schema (no additionalProperties: false) and
# then splats every argument into `tool.call(**args)`, so a tool with strict
# keywords must tolerate unknown keys (as add_item_to_box does) rather than
# raising ArgumentError and surfacing a JSON-RPC internal error.
MCP_TOOL_VALID_ARGS = {
  "add_item_to_box" => ->(_ctx) { { box_number: 3, name: "Mug" } },
  "add_media_to_box" => ->(_ctx) { { box_number: 3, signed_id: "not-a-real-signed-id" } },
  "get_box_contents" => ->(_ctx) { { box_number: 3 } },
  "search_items" => ->(_ctx) { { query: "kettle" } },
  "move_item" => ->(ctx) { { item_id: ctx.item.id, to_box_number: 99 } },
  "mark_unpacked" => ->(ctx) { { item_id: ctx.item.id } },
  "list_boxes" => ->(_ctx) { {} },
  "get_volume_summary" => ->(_ctx) { {} },
  "create_media_upload" => ->(_ctx) { { byte_size: 100 } }
}.freeze

RSpec.describe "MCP tools tolerate extra arguments" do
  let(:admin) { create(:user) }
  let(:move) { create(:move, created_by: admin) }
  let(:raw_token) { MoveIntegrationToken.generate_raw_token }
  let!(:box) { create(:box, move:, number: 3, status: "packing") }
  let(:item) { create(:item, move:, box:, name: "Kettle") }

  before do
    create(:move_integration_token, move:, created_by: admin,
                                    token_digest: MoveIntegrationToken.digest(raw_token))
    allow_any_instance_of(McpController).to receive(:current_tenant).and_return("acme") # rubocop:disable RSpec/AnyInstance
  end

  def tool_call(name, arguments)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json",
                "Authorization" => "Bearer #{raw_token}" }
    body = { jsonrpc: "2.0", id: 1, method: "tools/call",
             params: { name:, arguments: arguments.merge(speculative_flag: true) } }.to_json
    post "/mcp", params: body, headers: headers
    response.parsed_body
  end

  it "covers every registered tool" do
    expect(MCP_TOOL_VALID_ARGS.keys).to match_array(MoveMcp::ServerBuilder::TOOLS.map(&:name_value))
  end

  MCP_TOOL_VALID_ARGS.each do |tool, args|
    it "#{tool} returns a tool result, not an internal error, when given an unknown argument" do
      body = tool_call(tool, args.call(self))

      aggregate_failures do
        expect(body["error"]).to be_nil
        expect(body["result"]).to be_present
      end
    end
  end
end
