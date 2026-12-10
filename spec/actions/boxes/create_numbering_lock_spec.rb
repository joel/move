# frozen_string_literal: true

require "rails_helper"

# Real-lock proof for Boxes::Create auto-numbering (#1091). A second
# connection holds the Move row lock (another member's Add box mid-flight),
# the create starts and blocks on that lock, then the other member commits
# the next number. The create must pick its number UNDER the lock, so it gets
# the one after, instead of the stale pre-lock MAX + 1 and a duplicate error.
#
# Transactional fixtures are off for this file: the second connection cannot
# see rows the test transaction never committed. Rows are cleaned by
# truncating every table this example populated (all start empty).
RSpec.describe Boxes::Create do
  self.use_transactional_tests = false

  let(:creator) { create(:user) }
  let(:move) { create(:move, created_by: creator) }

  around do |example|
    conn = ActiveRecord::Base.connection
    tables = conn.tables - %w[schema_migrations ar_internal_metadata]
    empty = tables.select { |t| conn.select_value("SELECT 1 FROM #{conn.quote_table_name(t)} LIMIT 1").nil? }
    example.run
  ensure
    dirty = empty.reject { |t| conn.select_value("SELECT 1 FROM #{conn.quote_table_name(t)} LIMIT 1").nil? }
    conn.execute("TRUNCATE #{dirty.map { |t| conn.quote_table_name(t) }.join(", ")} CASCADE") if dirty.any?
  end

  before { allow(Rails.event).to receive(:notify) }

  # Holds the Move row lock on another connection until `release` is popped,
  # then inserts Box `number` and commits (another member's Add box).
  def hold_move_lock_then_add(move_id, number, locked:, release:)
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          Move.unscoped.where(id: move_id).lock(BaseAction::PARENT_ROW_LOCK).pick(:id)
          locked << true
          release.pop
          create(:box, move: Move.find(move_id), number:)
        end
      end
    end
  end

  def wait_for_lock_waiter
    50.times do
      waiting = ActiveRecord::Base.connection.select_value(<<~SQL.squish).to_i
        SELECT count(*) FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database()
      SQL
      return if waiting.positive?

      sleep 0.1
    end
    raise "the create never blocked on the Move row lock"
  end

  it "numbers a concurrent auto-numbered create after the box committed meanwhile" do
    create(:box, move:, number: "1")
    locked = Queue.new
    release = Queue.new
    holder = hold_move_lock_then_add(move.id, "2", locked:, release:)
    locked.pop

    creating = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        described_class.new.call(move: Move.find(move.id), params: {}, creator:)
      end
    end
    wait_for_lock_waiter
    release << true
    holder.join
    result = creating.value

    expect(result).to be_success, -> { "expected a number, got #{result.failure.full_messages}" }
    expect(result.value!.number).to eq("3")
    expect(move.boxes.order(:number).pluck(:number)).to eq(%w[1 2 3])
  end
end
