# frozen_string_literal: true

require "rails_helper"

# #1104 — AI clients often send speculative arguments a tool doesn't declare.
# Tools::Base drops undeclared keys before dispatch, so every registered tool
# ignores them (instead of an ArgumentError → JSON-RPC internal error), while
# the gem's required-argument and type checks still reject bad input.
RSpec.describe "MCP tool arguments" do
  let(:admin) { create(:user) }
  let(:move) { create(:move, created_by: admin) }
  let(:raw_token) { MoveIntegrationToken.generate_raw_token }

  before do
    create(:move_integration_token, move:, created_by: admin,
                                    token_digest: MoveIntegrationToken.digest(raw_token))
    allow_any_instance_of(McpController).to receive(:current_tenant).and_return("acme") # rubocop:disable RSpec/AnyInstance
  end

  def tool_call(name, arguments)
    headers = { "Content-Type" => "application/json", "Accept" => "application/json",
                "Authorization" => "Bearer #{raw_token}" }
    body = { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name:, arguments: } }.to_json
    post "/mcp", params: body, headers: headers
    response.parsed_body
  end

  # A schema-valid value for every required property. The records don't exist,
  # so each tool answers with its own "not found" tool result — still a result.
  def required_arguments(tool)
    schema = tool.input_schema_value.to_h
    Array(schema[:required]).to_h do |key|
      value = schema.dig(:properties, key.to_sym, :type) == "integer" ? 999 : SecureRandom.uuid
      [key, value]
    end
  end

  MoveMcp::ServerBuilder::TOOLS.each do |tool|
    # Base drops undeclared keys, so a keyword missing from the schema would
    # silently never arrive — every one the tool reads must be declared.
    it "#{tool.name_value} declares every keyword its call reads in input_schema" do
      own_call = tool.method(:call).super_method # past the prepended filter
      keywords = own_call.parameters.filter_map { |type, name| name if %i[key keyreq].include?(type) }
      declared = (tool.input_schema_value.to_h[:properties] || {}).keys.map(&:to_sym)

      aggregate_failures do
        expect(keywords - [:server_context] - declared).to be_empty
        expect(own_call.parameters.map(&:first)).not_to include(:keyrest)
      end
    end

    it "#{tool.name_value} ignores an unknown argument instead of an internal error" do
      body = tool_call(tool.name_value, required_arguments(tool).merge(speculative_flag: true))

      aggregate_failures do
        expect(body["error"]).to be_nil
        expect(body["result"]).to be_present
      end
    end
  end

  it "still passes the declared arguments through alongside an unknown one" do
    box = create(:box, move:, number: 3, status: "packing")

    expect { tool_call("add_item_to_box", { box_number: 3, name: "Kettle", quantity: 4 }) }
      .to change { box.items.where(name: "Kettle").count }.by(1)
  end

  it "still rejects a missing required argument" do
    body = tool_call("get_box_contents", { speculative_flag: true })

    aggregate_failures do
      expect(body.dig("result", "isError")).to be(true)
      expect(body.to_json).to include("Missing required arguments: box_number")
    end
  end

  it "still rejects a declared argument of the wrong type" do
    body = tool_call("get_box_contents", { box_number: "three", speculative_flag: true })

    aggregate_failures do
      expect(body.dig("result", "isError")).to be(true)
      expect(body.to_json).to include("Invalid arguments")
    end
  end
end
