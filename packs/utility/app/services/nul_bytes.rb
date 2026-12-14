# frozen_string_literal: true

# Postgres refuses a NUL byte ("\u0000") in text: the pg adapter raises
# ArgumentError "string contains null byte", which surfaced as a 500 or a
# JSON-RPC internal error (#1105). Untrusted text runs through this ONE helper
# where it enters the app (MCP tool arguments, the MCP upload filename, web item
# params), so no NUL is ever stored. Non-strings pass through unchanged.
module NulBytes
  NUL = "\u0000"

  #: (untyped value) -> untyped
  def self.strip(value)
    value.is_a?(String) ? value.delete(NUL) : value
  end

  #: (Hash[untyped, untyped] hash) -> Hash[untyped, untyped]
  def self.strip_values(hash)
    hash.transform_values { |value| strip(value) }
  end
end
