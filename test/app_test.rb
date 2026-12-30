# frozen_string_literal: true

require_relative "test_helper"
require "stringio"

class AppTest < Minitest::Test
  FakeTerminal = Struct.new(:cwd, :closed) do
    def close = self.closed = true
  end

  def test_close_last_tab_leaves_a_recoverable_empty_app
    app = app_with(1)
    app.close_active
    assert_empty app.tabs
    assert_equal 0, app.active_index
    assert_nil app.next_tab
    assert_nil app.previous_tab
  end

  def test_the_active_tab_stays_when_another_one_closes
    {[1, 0] => [3, 0], [2, 0] => [3, 1], [2, 1] => [3, 1], [1, 2] => [1, 1], [1, 1] => [2, 1], [2, 2] => [1, 1], [0, 0] => [1, 0]}.each do |(active, closed), (shown, index)|
      app = app_with(3)
      app.select(active)
      tab = app.tabs[closed]
      app.close(tab)
      assert tab.terminal.closed
      expected = active == closed ? [0, 1, 2] - [closed] : [active]
      assert_includes expected.map(&:to_s), app.active_tab.title, [active, closed].inspect
      assert_equal index, app.active_index, [active, closed].inspect
    end
  end

  def test_tabs_are_chosen_in_a_circle_and_by_their_number
    app = app_with(3)
    assert_equal %w[1 2 0], Array.new(3) { app.next_tab.then { app.active_tab.title } }
    assert_equal %w[2 1 0], Array.new(3) { app.previous_tab.then { app.active_tab.title } }
    chosen = [2, 3, 0, -1, 4].map { |index| app.select(index).then { app.active_tab.title } }
    assert_equal %w[2 2 0 0 0], chosen
    app.close_active
    assert_equal %w[1 2], app.tabs.map(&:title)
  end

  def test_split_wraps_existing_tab_and_adds_new_tab
    first = Object.new
    second = Object.new
    pane = Yildun::Pane.new(first)

    pane.split(second)

    refute pane.leaf?
    assert_equal [first, second], pane.children.map { |child| child.children.first }
    assert_equal :horizontal, pane.orientation
  end

  def test_split_fills_an_empty_pane_and_takes_panes_as_they_are
    inner = Yildun::Pane.new(:first)
    pane = Yildun::Pane.new
    assert_same pane, pane.split(inner)
    assert pane.leaf?
    assert_equal [inner], pane.children
    assert_equal [:first], Yildun::Pane.new.split(:first).children.first.children

    assert_same pane, pane.split(other = Yildun::Pane.new(:second), orientation: :vertical)
    assert_equal [[inner, other], :vertical], [pane.children, pane.orientation]
  end

  def test_console_renders_grid_without_a_tty
    output = StringIO.new
    terminal = Struct.new(:screen).new(Struct.new(:lines).new(["hello"]))
    Yildun::Console.new(terminal, input: StringIO.new, output: output).render
    assert_equal "\e[H\e[2Khello\r\n", output.string
  end

  def test_console_only_prints_the_screen_when_its_input_is_not_a_terminal
    output = StringIO.new
    output.define_singleton_method(:tty?) { true }
    terminal = Struct.new(:screen).new(Struct.new(:lines).new(["hello"]))
    File.open(__FILE__) { |input| Yildun::Console.new(terminal, input: input, output: output).run }
    assert_equal "\e[H\e[2Khello\r\n", output.string
  end

  private

  def app_with(count)
    app = Yildun::App.allocate
    app.instance_variable_set(:@tabs, Array.new(count) { |index| Yildun::Tab.new(FakeTerminal.new("/tmp"), title: index.to_s) })
    app.instance_variable_set(:@active_index, 0)
    app
  end
end
