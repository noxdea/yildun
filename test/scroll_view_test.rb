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

  private

  def print_lines(lines)
    lines.each { |line| @vt.feed("#{"\r\n" if @started}#{line}"); @started = true }
  end

  def text(view = @view) = view.rows.map { |cells| cells.map(&:text).join.rstrip }
  def marked = @view.rows.map { |cells| cells.each_index.select { |index| cells[index].background } }
end
