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
#
# Every cross-thread wait is bounded (#1093): a broken lock order fails the
# example with a message instead of hanging the run, and the holder always
# rolls back (releasing the Move lock) before the cleanup TRUNCATE.
RSpec.describe "Box numbering locks (#1091)" do # rubocop:disable RSpec/DescribeClass -- covers two actions
  self.use_transactional_tests = false

  # Seconds any single cross-thread wait may take before the example fails.
  def wait_seconds = 10

  let(:creator) { create(:user) }
  let(:move) { create(:move, created_by: creator) }

  around do |example|
    conn = ActiveRecord::Base.connection
    tables = conn.tables - %w[schema_migrations ar_internal_metadata]
    empty = tables.select { |t| conn.select_value("SELECT 1 FROM #{conn.quote_table_name(t)} LIMIT 1").nil? }
    example.run
  ensure
    truncate_populated(conn, empty)
  end

  before { allow(Rails.event).to receive(:notify) }

  # Reason: lock_timeout makes a lock still held by a stray connection fail the
  # cleanup with an error instead of blocking TRUNCATE's ACCESS EXCLUSIVE forever.
  def truncate_populated(conn, empty)
    dirty = empty.reject { |t| conn.select_value("SELECT 1 FROM #{conn.quote_table_name(t)} LIMIT 1").nil? }
    return if dirty.empty?

    conn.transaction do
      conn.execute("SET LOCAL lock_timeout = '#{wait_seconds}s'")
      conn.execute("TRUNCATE #{dirty.map { |t| conn.quote_table_name(t) }.join(", ")} CASCADE")
    end
  end

  # Runs `action` on its own connection while another connection holds the
  # Move row lock; once `action` is waiting on it, the holder runs `meanwhile`
  # and commits. Returns the action's result.
  def run_behind_move_lock(action, meanwhile:)
    release = Queue.new
    # Reason: each thread handle is assigned before its startup is awaited, so
    # the ensure below can stop it even when that await times out.
    holder, locked = hold_move_lock(release, meanwhile)
    await(locked, holder, "the holder never took the Move row lock")
    acting, pids = start_action(action)
    wait_for_lock_waiter(await(pids, acting, "the action never started"))
    release << :commit
    finish(holder, "the lock holder")
    finish(acting, "the action").value
  ensure
    release << :rollback # no-op once the holder has popped :commit
    [holder, acting].compact.each { |thread| stop(thread) }
  end

  # Holds the Move row lock in its own transaction until `release` says :commit
  # (run `meanwhile`, then commit) or anything else / a timeout (roll back).
  def hold_move_lock(release, meanwhile)
    locked = Queue.new
    holder = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do
        ActiveRecord::Base.transaction do
          Move.unscoped.where(id: move.id).lock(BaseAction::PARENT_ROW_LOCK).pick(:id)
          locked << true
          raise ActiveRecord::Rollback unless release.pop(timeout: wait_seconds) == :commit

          meanwhile.call
        end
      end
    end
    holder.report_on_exception = false
    [holder, locked]
  end

  # Starts `action` on its own connection; returns the thread and a queue that
  # receives that connection's backend pid, so the wait check looks at it only.
  def start_action(action)
    pids = Queue.new
    acting = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |conn|
        pids << conn.select_value("SELECT pg_backend_pid()").to_i
        action.call
      end
    end
    acting.report_on_exception = false
    [acting, pids]
  end

  # Pops `queue` within wait_seconds; re-raises `thread`'s error if it died first.
  def await(queue, thread, message)
    value = queue.pop(timeout: wait_seconds)
    return value unless value.nil?

    thread.join(0) # surfaces the thread's own exception, if it raised
    raise "#{message} within #{wait_seconds}s"
  end

  def finish(thread, name)
    thread.join(wait_seconds) || raise("#{name} did not finish within #{wait_seconds}s (deadlock or lost wake-up?)")
  end

  # Last resort after a failure: a killed thread still runs its ensure blocks,
  # so its transaction rolls back and the connection returns to the pool.
  # Reason: Thread#join re-raises the thread's own error. That error already
  # surfaced through finish/await (or is about to), so swallowing it here keeps
  # the original failure and lets the next thread be stopped too.
  def stop(thread)
    return if thread.join(wait_seconds)

    thread.kill
    thread.join(wait_seconds)
  rescue StandardError
    nil
  end

  def wait_for_lock_waiter(pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait_seconds
    until Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      waiting = ActiveRecord::Base.connection.select_value(<<~SQL.squish)
        SELECT 1 FROM pg_stat_activity WHERE pid = #{Integer(pid)} AND wait_event_type = 'Lock'
      SQL
      return if waiting

      sleep 0.05
    end
    raise "the action (pid #{pid}) never blocked on the Move row lock within #{wait_seconds}s"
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
