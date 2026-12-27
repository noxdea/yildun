# frozen_string_literal: true

require_relative "test_helper"

class ScrollViewTest < Minitest::Test
  def setup
    @grid = Tarazed::Grid.new(columns: 20, rows: 3, scrollback: 10)
    @vt = Tarazed::VT.new(@grid)
    print_lines(1..8)
    @view = Yildun::ScrollView.new(@grid, height: 3)
  end

  def test_moves_within_the_history_and_the_screen
    assert_equal %w[6 7 8], text
    assert_equal %w[5 6 7], text(@view.scroll(-1))
    assert_equal %w[3 4 5], text(@view.page(-1))
    assert_equal %w[1 2 3], text(@view.scroll(-100))
    assert_equal %w[6 7 8], text(@view.to_end)
    assert_equal %w[1 2 3], text(@view.to_start)
    assert_equal "line 1/8", @view.status
  end

  def test_stays_on_its_text_while_output_arrives_until_the_text_is_gone
    @view.to_start.scroll(2)
    print_lines(9..12)
    assert_equal %w[3 4 5], text
    print_lines(13..30)
    assert_equal %w[18 19 20], text(@view.scroll(0))
  end

  def test_search_starts_at_the_newest_match_and_wraps
    @vt.feed("\r\nError one\r\nplain\r\nerror two error")
    @view.to_end.search("error")
    assert_equal ["Error one", "plain", "error two error"], text
    assert_equal [[], (0..4).to_a + (10..14).to_a], marked.values_at(1, 2)
    assert_match %r{"error" 2/2\z}, @view.status
    assert_match %r{"error" 1/2\z}, @view.older_match.status
    assert_match %r{"error" 2/2\z}, @view.older_match.status
    assert_match %r{"Error" 1/1\z}, @view.search("Error").status
    assert_match(/"\.\*" not found\z/, @view.search(".*").status)
    assert_equal [[], [], []], marked
  end

  def test_search_shows_and_marks_wide_text_in_old_rows
    print_lines(["日本語 検索"] + (1..6).to_a)
    @view.to_end.search("検索")
    assert_includes text, "日本語 検索"
    assert_equal [[7, 9]], marked.reject(&:empty?)
  end

  def test_selects_rows_across_the_history_and_follows_the_selection
    assert_equal "8", @view.start_selection.selected_text
    assert_equal %w[3 4 5], text(@view.scroll(-5))
    assert_equal "3\n4\n5\n6\n7\n8", @view.selected_text
    assert_equal [true] * 3, inverted
    assert_equal %w[4 5 6 7 8], @view.scroll(1).selected_text.lines(chomp: true)
    assert_equal [false, true, true], inverted
    @view.clear_selection
    assert_equal ["", [false] * 3], [@view.selected_text, inverted]
    assert_equal "7", @view.search("7").start_selection.selected_text
  end

  def test_selected_text_joins_wrapped_rows_and_skips_rows_that_are_gone
    print_lines(["#{"a" * 20}bc", "end"])
    assert_equal "#{"a" * 20}bc\nend", @view.to_end.start_selection.scroll(-2).selected_text
    print_lines(1..12)
    assert_equal "end", @view.selected_text
    print_lines(1..30)
    assert_equal "", @view.selected_text
  end

  private

  def test_goes_from_command_to_command_and_selects_their_output
    run = lambda do |name, output, code|
      @vt.feed("\r\n\e]133;A\a$ \e]133;B\a#{name}\r\n\e]133;C\a#{output.map { |line| "#{line}\r\n" }.join}\e]133;D;#{code}\a\e[A")
    end
    run.call("one", %w[a b], 0)
    run.call("two", [], 2)
    run.call("three", %w[c d e], 0)
    @vt.feed("\r\n$ ")
    view = Yildun::ScrollView.new(@grid, height: 3, commands: @vt.method(:commands))
    assert_equal ["$ three", "c", "d"], text(view.older_command)
    assert_match(/  \$ three\z/, view.status)
    assert_equal "c\nd\ne", view.select_output.selected_text
    view.clear_selection
    assert_match(/  \$ two \(exit 2\)\z/, view.older_command.status)
    refute view.select_output.selecting?
    assert_equal ["$ one", "a", "b"], text(view.older_command)
    assert_equal ["$ one", "a", "b"], text(view.older_command)
    assert_equal "$ two", text(view.newer_command).first
    refute_match(/\$/, view.scroll(-1).status)
    assert_equal "a\nb", view.select_output.selected_text
    print_lines(1..30)
    assert_equal %w[21 22 23], text(view.tap(&:clear_selection).older_command.scroll(0))
    assert_equal text, text(@view.older_command)
  end

  def inverted = @view.rows.map { |cells| cells.all? { |cell| cell.attributes[:inverse] } }

  def print_lines(lines)
    lines.each { |line| @vt.feed("#{"\r\n" if @started}#{line}"); @started = true }
  end

  def text(view = @view) = view.rows.map { |cells| cells.map(&:text).join.rstrip }
  def marked = @view.rows.map { |cells| cells.each_index.select { |index| cells[index].background } }
end
