# frozen_string_literal: true

# pack_public: true -- public API of packs/search: the search query action (controller + MCP tool call it).
# Kept in its layer (not app/public) so the architecture fitness tests keep
# governing it; the sigil exposes it past enforce_privacy. See packwerk-boundaries.md.

module Search
  # Move-scoped hybrid item search (Domain §7; Technical Foundation §11.4).
  # Combines full-text (tsvector), trigram fuzzy (pg_trgm), and semantic
  # (pgvector cosine) signals with an exact-match boost, over the
  # item_search_documents projection. Degrades to lexical/trigram when no query
  # embedding is available (provider off / blank). Excludes needs_correction,
  # removed, and false-positive items unless `include_hidden:` is set (§7.4).
  #
  # Returns Success(Array<Result>) ordered best-first. Each Result carries the
  # item plus its box number, room, and a match explanation.
  class Items < BaseAction
    Result = Data.define(:item, :box_number, :room_name, :score, :matched_on)

    LIMIT = 50
    TRGM_THRESHOLD = 0.2          # min trigram similarity to qualify as a match
    SEMANTIC_MAX_DISTANCE = 0.55  # max cosine distance to qualify semantically
    WEIGHTS = { lexical: 1.0, trigram: 0.6, name: 1.0, semantic: 0.8, exact: 2.0 }.freeze

    # A box reference in the query (#1096): "Box 007" / "box 7" / "box #7"
    # anywhere, "#007" as its own word, or a bare number as the whole query.
    # Labels print the padded number, the index holds the raw one, so both are
    # parsed to an integer and compared numerically. 18 digits keeps it in bigint.
    BOX_REFERENCE = /\bbox\s*#?\s*(?<n>\d{1,18})\b|(?:\A|\s)#(?<n>\d{1,18})\b|\A(?<n>\d{1,18})\z/i

    # The referenced box's items, matched in SQL. The CASE guards the cast so only
    # integer-shaped numbers are cast to bigint; :box is NULL for a non-box query,
    # so COALESCE turns the leg off.
    BOX_HIT_SQL = "COALESCE(CASE WHEN boxes.number ~ '^[0-9]{1,18}$' " \
                  "THEN CAST(boxes.number AS bigint) = CAST(:box AS bigint) END, FALSE)"

    # The query as a literal substring of the item's text or name.
    EXACT_TEXT_SQL = "(item_search_documents.search_text ~* :exact OR items.name ~* :exact)"

    #: (move: untyped, query: untyped, ?include_hidden: bool, ?embedder: untyped) -> Dry::Monads::Result[untyped, untyped]
    def call(move:, query:, include_hidden: false, embedder: nil)
      # Reason: Postgres text cannot hold U+0000, so a NUL in a bind raises (#1101).
      q = query.to_s.delete("\u0000").strip
      return Success([]) if q.blank?

      # Embed the query with this Move's own provider (#232) so the query vector
      # lives in the same space as the stored item vectors. A fake/keyless Move
      # yields the Fake embedder; the semantic leg is dropped only when the vector
      # is nil (blank query / provider failure).
      embedder ||= EmbeddingProviders.for_move(move)

      vector, model = safe_query_embedding(embedder, q)
      rows = run(move, q, vector, model, include_hidden)
      Success(rows.map { |r| to_result(r) })
    end

    private

    # A query-embedding failure must not 500 the search — drop the semantic leg
    # and serve lexical/trigram results (Domain §7.3 graceful fallback). Returns
    # [vector, model] so the semantic leg can be pinned to the current provider's
    # model (#251); [nil, nil] drops the leg entirely.

    #: (untyped embedder, untyped query) -> [untyped, untyped]
    def safe_query_embedding(embedder, query)
      result = embedder.embed(query)
      result.vector ? [result.vector, result.model] : [nil, nil]
    rescue StandardError => e # rubocop:disable Move/BroadRescue -- §7.3 drop semantic leg, serve lexical
      Rails.logger.warn("[search] query embedding failed: #{e.class}: #{e.message}")
      [nil, nil]
    end

    #: (untyped move, untyped query, untyped vector, untyped model, bool include_hidden) -> untyped
    def run(move, query, vector, model, include_hidden)
      scope = include_hidden ? move.items : move.items.searchable
      scope
        .joins(:search_document, :box)
        .joins("LEFT JOIN rooms ON rooms.id = boxes.room_id")
        .select(Arel.sql(sanitize(select_sql(vector), query, vector, model)))
        .where(match_sql(vector), **binds(query, vector, model))
        .order(Arel.sql("score DESC"))
        .limit(LIMIT)
    end

    # AR's `.select` does not bind params (only `.where` does), so the SELECT is
    # sanitized here. `CAST(:vec AS vector)` is used instead of `::vector` because
    # `::` collides with Rails' `:name` placeholder parsing.

    #: (String sql, untyped query, untyped vector, untyped model) -> String
    def sanitize(sql, query, vector, model)
      ActiveRecord::Base.sanitize_sql_array([sql, binds(query, vector, model)])
    end

    #: (untyped vector) -> String
    def select_sql(vector)
      lexical = "ts_rank_cd(item_search_documents.search_tsvector, plainto_tsquery('english', :q))"
      trigram = "similarity(item_search_documents.search_text, :q)"
      # Name trigram (focused, undiluted by box/room context) — drives
      # fuzzy recall on the most important field, e.g. "blow dryer" ~ "Hair dryer".
      name = "similarity(items.name, :q)"
      semantic = vector ? semantic_score_sql : "0.0"
      boost = "(CASE WHEN #{EXACT_TEXT_SQL} OR #{BOX_HIT_SQL} THEN 1 ELSE 0 END)"
      <<~SQL.squish
        items.*,
        boxes.number AS result_box_number,
        rooms.name AS result_room_name,
        #{lexical} AS lexical_score,
        GREATEST(#{trigram}, #{name}) AS trigram_score,
        #{semantic} AS semantic_score,
        #{exact_hit_sql} AS exact_hit,
        (#{lexical} * #{WEIGHTS[:lexical]} + #{trigram} * #{WEIGHTS[:trigram]}
         + #{name} * #{WEIGHTS[:name]} + #{semantic} * #{WEIGHTS[:semantic]}
         + #{boost} * #{WEIGHTS[:exact]}) AS score
      SQL
    end

    # The "Exact match" badge (#1099). Every item of the referenced box keeps the
    # exact boost in the score, but is only badged when the rest of the query
    # (the words around the box reference, :rest) also matches it, or when
    # nothing but the box reference and stopwords is left ("Box 007", "in box 7").
    # numnode() is 0 for a blank or stopword-only tsquery.

    #: () -> String
    def exact_hit_sql
      rest = "plainto_tsquery('english', :rest)"
      "(CASE WHEN #{EXACT_TEXT_SQL} OR (#{BOX_HIT_SQL} AND (numnode(#{rest}) = 0 " \
        "OR item_search_documents.search_tsvector @@ #{rest})) THEN 1 ELSE 0 END)"
    end

    #: (untyped vector) -> String
    def match_sql(vector)
      conditions = [
        "item_search_documents.search_tsvector @@ plainto_tsquery('english', :q)",
        "similarity(item_search_documents.search_text, :q) >= #{TRGM_THRESHOLD}",
        "similarity(items.name, :q) >= #{TRGM_THRESHOLD}",
        "item_search_documents.search_text ~* :exact",
        BOX_HIT_SQL
      ]
      conditions << semantic_match_sql if vector
      "(#{conditions.join(" OR ")})"
    end

    # Only trust a stored vector embedded with the SAME model as the current query
    # (#251). A whole-Move re-embed can race a provider/key change so a row keeps a
    # stale-space vector; pinning to embedding_model = :model ignores it (the row
    # degrades to lexical/trigram) instead of mis-ranking it against a query vector
    # from a different space.

    #: () -> String
    def semantic_match_clause
      "item_search_documents.embedding IS NOT NULL AND item_search_documents.embedding_model = :model"
    end

    #: () -> String
    def semantic_score_sql
      "(CASE WHEN #{semantic_match_clause} " \
        "THEN 1 - (item_search_documents.embedding <=> CAST(:vec AS vector)) ELSE 0 END)"
    end

    #: () -> String
    def semantic_match_sql
      "(#{semantic_match_clause} " \
        "AND (item_search_documents.embedding <=> CAST(:vec AS vector)) <= #{SEMANTIC_MAX_DISTANCE})"
    end

    #: (untyped query, untyped vector, untyped model) -> Hash[Symbol, untyped]
    def binds(query, vector, model)
      h = { q: query, exact: exact_pattern(query), box: box_reference(query), rest: rest_of(query) }
      if vector
        h[:vec] = "[#{vector.map { |f| f.to_f.round(8) }.join(",")}]"
        h[:model] = model
      end
      h
    end

    # Case-insensitive substring match (was ILIKE '%q%'), as a POSIX regex so a
    # query that starts/ends on a digit can't bleed into a longer number: "Box 7"
    # must not exact-hit "Box 70".."Box 79" (#1096). Every non-alphanumeric is
    # backslash-escaped, which a Postgres ARE reads as that literal character.

    #: (String query) -> String
    def exact_pattern(query)
      escaped = query.gsub(/[^[:alnum:][:space:]]/) { |c| "\\#{c}" }
      left = query.match?(/\A\d/) ? "(^|[^0-9])" : ""
      right = query.match?(/\d\z/) ? "([^0-9]|$)" : ""
      "#{left}#{escaped}#{right}"
    end

    #: (String query) -> Integer?
    def box_reference(query)
      query[BOX_REFERENCE, "n"]&.to_i
    end

    # The query without its box reference: "microscope in box 7" -> "microscope in".

    #: (String query) -> String
    def rest_of(query)
      query.sub(BOX_REFERENCE, " ").squish
    end

    #: (untyped record) -> untyped
    def to_result(record)
      Result.new(
        item: record,
        box_number: record.read_attribute("result_box_number"),
        room_name: record.read_attribute("result_room_name"),
        score: record.read_attribute("score").to_f.round(4),
        matched_on: matched_on(record)
      )
    end

    # Strongest signal that qualified, for the UI's match explanation.

    #: (untyped record) -> Symbol
    def matched_on(record)
      return :exact if record.read_attribute("exact_hit").to_i == 1
      return :lexical if record.read_attribute("lexical_score").to_f.positive?
      return :semantic if record.read_attribute("semantic_score").to_f >= record.read_attribute("trigram_score").to_f

      :fuzzy
    end
  end
end
