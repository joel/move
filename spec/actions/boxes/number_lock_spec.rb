# frozen_string_literal: true

require "rails_helper"

# Real-lock proof for box numbering (#1091). Another connection holds the Move
# row lock (another member's Add box mid-flight); the action under test starts
# and must block on that lock BEFORE it does anything the holder could collide
# with, then the holder commits.
#
# - Create must pick its number UNDER the lock: it gets the number after the
#   one committed meanwhile, not the stale pre-lock MAX + 1 and a duplicate error.
# - Update must take the lock before inserting a new room: inserting it first
#   deadlocks against a holder adding the same room (unique room-name index).
#
# Transactional fixtures are off for this file: the second connection cannot
# see rows the test transaction never committed. Rows are cleaned by
# truncating every table this example populated (all start empty).
RSpec.describe "Box numbering locks (#1091)" do # rubocop:disable RSpec/DescribeClass -- covers two actions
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

  # Runs `action` on its own connection while another connection holds the
  # Move row lock; once `action` is waiting on it, the holder runs `meanwhile`
  # and commits. Returns the action's result.
  def run_behind_move_lock(action, meanwhile:)
    locked = Queue.new
    release = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          Move.unscoped.where(id: move.id).lock(BaseAction::PARENT_ROW_LOCK).pick(:id)
          locked << true
          release.pop
          meanwhile.call
        end
      end
    end
    locked.pop
    acting = Thread.new { ActiveRecord::Base.connection_pool.with_connection { action.call } }
    wait_for_lock_waiter
    release << true
    holder.join
    acting.value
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
    raise "the action never blocked on the Move row lock"
  end

  describe Boxes::Create do
    it "numbers a concurrent auto-numbered create after the box committed meanwhile" do
      create(:box, move:, number: "1")

      result = run_behind_move_lock(
        -> { described_class.new.call(move: Move.find(move.id), params: {}, creator:) },
        meanwhile: -> { create(:box, move: Move.find(move.id), number: "2") }
      )

      expect(result).to be_success, -> { "expected a number, got #{result.failure.full_messages}" }
      expect(result.value!.number).to eq("3")
      expect(move.boxes.order(:number).pluck(:number)).to eq(%w[1 2 3])
    end
  end

  describe Boxes::Update do
    it "takes the Move lock before adding a new room, so it can't deadlock with a create adding it too" do
      box = create(:box, move:, number: "1")

      result = run_behind_move_lock(
        lambda {
          described_class.new.call(box: Box.find(box.id), params: { number: "5", room_name: "Attic" }, editor: creator)
        },
        meanwhile: -> { Move.find(move.id).rooms.create!(name: "Attic") }
      )

      expect(result).to be_success, -> { "expected success, got #{result.failure.full_messages}" }
      expect(move.rooms.where(name: "Attic").count).to eq(1)
      expect(box.reload).to have_attributes(number: "5", room: move.rooms.find_by(name: "Attic"))
    end
  end
end
