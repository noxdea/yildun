# frozen_string_literal: true

require_relative "test_helper"

class TerminalTest < Minitest::Test
  FakeSession = Struct.new(:screen, :vt) do
    Command = Struct.new(:exit_status)

    def input(value) = value
    def paste(value) = value
    def key(name, **modifiers) = [name, modifiers]
    def mouse(**event) = event
    def pump(timeout:) = false
    def cwd = "/tmp"
    def close = true
    def resize(columns:, rows:) = [columns, rows]
    def commands = [Command.new(0), Command.new(1), Command.new(2)]
  end

  def test_terminal_delegates_search_and_focus
    grid = Tarazed::Grid.new(columns: 8, rows: 2)
    vt = Tarazed::VT.new(grid)
    vt.feed("hello")
    terminal = Yildun::Terminal.new(command: ["sh"], session: FakeSession.new(grid, vt))
    assert_equal "hello", terminal.screen.lines.first
    assert_equal [], terminal.search("missing")
    assert_equal "", terminal.focus(active: true)
    assert_equal [1, 2], terminal.failed_commands.map(&:exit_status)
    assert_equal 2, terminal.last_command.exit_status
    assert_equal "typed", terminal.input("typed")
    assert terminal.close
    assert_equal [8, 2], terminal.resize(columns: 8, rows: 2)
    assert_equal "hello", terminal.selection([0, 0], [5, 0])
    assert_equal "paste", terminal.paste("paste")
    matches = terminal.search("l+", regex: true)
    assert_equal [{index: 0, text: "hello", range: 2...4}], matches
    assert_equal matches, Yildun::Search.new(terminal).call("ll")
    assert_equal ["enter", {shift: true}], terminal.key("enter", shift: true)
    assert_equal({button: :left, column: 1, row: 0}, terminal.mouse(button: :left, column: 1, row: 0))
  end

  def test_command_output_and_search
    grid = Tarazed::Grid.new(columns: 8, rows: 2)
    vt = Tarazed::VT.new(grid)
    vt.feed("output")
    command = Tarazed::Command.new(id: 1, prompt_row: 0, input: "echo output", output_range: 0..1,
      exit_status: 0, started_at: Time.now, finished_at: Time.now, cwd: "/tmp")
    session = FakeSession.new(grid, vt)
    session.define_singleton_method(:commands) { [command] }
    terminal = Yildun::Terminal.new(command: ["sh"], session: session)
    assert_equal "output", terminal.command_output(command)
    assert_equal [command], terminal.search_commands("ECHO")
  end

  def test_command_output_ends_before_the_next_prompt_and_starts_at_the_oldest_row
    {0 => ["", "", "", "e\nf"], 2 => ["", "d", "", "e\nf"], 5 => ["b", "c\nd", "", "e\nf"], 9 => ["a\nb", "c\nd", "", "e\nf"]}.each do |scrollback, expected|
      grid = Tarazed::Grid.new(columns: 20, rows: 4, scrollback: scrollback)
      vt = Tarazed::VT.new(grid)
      [%w[a b], %w[c d], [], %w[e f]].each do |lines|
        vt.feed("\e]133;A\a$ \e]133;B\arun\r\n\e]133;C\a#{lines.map { |line| "#{line}\r\n" }.join}\e]133;D;0\a")
      end
      vt.feed("$ typed")
      session = FakeSession.new(grid, vt)
      session.define_singleton_method(:commands) { vt.commands }
      terminal = Yildun::Terminal.new(command: ["sh"], session: session)
      assert_equal expected, terminal.commands.map { |command| terminal.command_output(command) }, scrollback
    end
  end

  def test_previous_and_next_command_stop_at_the_ends
    grid = Tarazed::Grid.new(columns: 8, rows: 2)
    terminal = -> { Yildun::Terminal.new(command: ["sh"], session: FakeSession.new(grid, Tarazed::VT.new(grid))) }
    backward = terminal.call
    assert_equal [2, 1, 0, 0], Array.new(4) { backward.previous_command.exit_status }
    assert_equal [1, 2, 2, 1], [:next_command, :next_command, :next_command, :previous_command].map { |name| backward.public_send(name).exit_status }
    forward = terminal.call
    assert_equal [0, 1, 2, 2], Array.new(4) { forward.next_command.exit_status }
  end

  def test_search_works_on_the_lines_of_a_screen_without_its_own_search
    screen = Struct.new(:lines).new(["one two", "three", "two"])
    terminal = Yildun::Terminal.new(command: ["sh"], session: FakeSession.new(screen, nil))
    expected = [{index: 0, text: "one two", range: 4...7}, {index: 2, text: "two", range: 0...3}]
    assert_equal expected, terminal.search("two")
    assert_equal expected, terminal.search("t.o", regex: true)
    assert_empty terminal.search("t.o")
    error = assert_raises(ArgumentError) { terminal.search("(", regex: true) }
    assert_match(/\Ainvalid search pattern: /, error.message)
  end

  def test_search_includes_the_scrollback
    grid = Tarazed::Grid.new(columns: 8, rows: 2)
    vt = Tarazed::VT.new(grid)
    vt.feed("one\r\ntwo\r\nthree\r\ntwo")
    terminal = Yildun::Terminal.new(command: ["sh"], session: FakeSession.new(grid, vt))
    assert_equal [1, 3], terminal.search("two").map { |match| match[:index] }
  end

  def test_command_output_is_empty_without_output
    grid = Tarazed::Grid.new(columns: 8, rows: 2)
    terminal = Yildun::Terminal.new(command: ["sh"], session: FakeSession.new(grid, Tarazed::VT.new(grid)))
    assert_equal ["", ""], [terminal.command_output(nil), terminal.command_output(Struct.new(:output_range).new(nil))]
  end
end
