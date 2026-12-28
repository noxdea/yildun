# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class ExecutableTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    skip "uses POSIX shell commands" if Gem.win_platform?
    @config = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@config) if @config
  end

  def test_headless_drains_output_written_before_a_quick_exit
    output, status = yildun("--headless", "--rows", "2", "--timeout", "20", "--command",
      "i=0; while [ $i -lt 20000 ]; do echo line-$i; i=$((i+1)); done; echo finished")
    assert_predicate status, :success?
    assert_equal "finished", output.strip.lines.last.chomp
  end

  def test_exit_status_is_propagated_on_request
    {"exit 3" => 3, "exit 0" => 0, "kill -TERM $$" => 143, "sleep 30" => 124}.each do |command, expected|
      _, status = yildun("--headless", "--exit-status", "--timeout", expected == 124 ? "0.5" : "10", "--command", command)
      assert_equal expected, status.exitstatus, command
    end
    _, status = yildun("--headless", "--timeout", "10", "--command", "exit 3")
    assert_equal 0, status.exitstatus
  end

  def test_profile_option_selects_a_named_profile
    settings(
      '{"profiles": {"greet": {"command": ["sh", "-c", "echo $GREETING"], "env": {"GREETING": "from-profile"}}}}')
    output, = yildun("--headless", "--timeout", "10", "--profile", "greet")
    assert_includes output, "from-profile"
  end

  def test_usage_errors_are_one_line_and_fail
    [["--nope"], ["--headless", "--columns", "0"], ["--headless", "--profile", "missing"],
      ["--headless", "--expect", "/missing/file"], []].each do |arguments|
      output, status = yildun(*arguments)
      refute_predicate status, :success?, arguments.inspect
      assert_match(/\Ayildun: .+\n\z/, output, arguments.inspect)
    end
  end

  def test_console_draws_colors_cursor_and_input_modes
    program = "printf '\\033[31mred\\033[0m plain\\n\\033[1;44mbold\\033[0m\\033[?1h\\033[?2004h\\n> '; sleep 30"
    outer = console(program) { |screen| screen.lines[2] == ">" && screen.cursor_visible }

    assert_equal ["red plain", "bold", ">", "", ""], outer.grid.lines
    assert_equal [1, nil], [outer.grid[0, 0].foreground, outer.grid[0, 4].foreground]
    assert_equal [4, {bold: true}], [outer.grid[1, 0].background, outer.grid[1, 0].attributes]
    assert_equal [2, 2], [outer.grid.cursor_x, outer.grid.cursor_y]
    assert_equal [true, true], outer.vt.modes.values_at(1, 2004)
  ensure
    outer&.close
  end

  def test_console_restores_the_outer_terminal
    outer = console("printf '\\033[?1000h\\033[?25lbye'; sleep 0.5") { |screen| screen.alternate? }
    wait_for(outer) { |screen| !screen.alternate? }

    refute outer.grid.alternate?
    assert outer.grid.cursor_visible
    refute outer.vt.modes[1000]
  ensure
    outer&.close
  end

  def test_console_opens_switches_and_closes_tabs
    settings('{"profiles": {"default": {"command": ["sh"], "env": {"PS1": "second> "}}}}')
    outer = console("PS1='first> ' exec sh") { |screen| screen.text.include?("first>") }
    outer.write("\x1dc")
    wait_for(outer) { |screen| screen.lines[0] == "second>" }
    assert_equal " 1 command  2 default", outer.grid.lines[4]
    assert_equal [{}, {inverse: true}], [1, 13].map { |column| outer.grid[4, column].attributes }

    outer.write("stty size\r")
    wait_for(outer) { |screen| screen.lines.include?("4 40") }
    outer.write("\x1d1")
    wait_for(outer) { |screen| screen.lines[0] == "first>" }
    outer.write("\x1dnexit\r")
    wait_for(outer) { |screen| screen.lines[0] == "first>" && screen.lines[4].empty? }
    outer.write("stty size\r")
    wait_for(outer) { |screen| screen.lines.include?("5 40") }
    outer.write("\x1dx")
    wait_for(outer) { |screen| !screen.alternate? }
  ensure
    outer&.close
  end

  def test_console_scrolls_and_searches_the_history
    outer = console("seq 1 50; cat") { |screen| screen.lines.include?("50") }
    outer.write("\x1d[g")
    wait_for(outer) { |screen| screen.lines[0] == "1" }
    assert_match(%r{\A line 1/51  / search}, outer.grid.lines[4])
    refute outer.grid.cursor_visible

    outer.write("/33\r")
    wait_for(outer) { |screen| screen.lines[4].include?('"33" 1/1') }
    row = outer.grid.lines.index("33")
    assert_equal 2, outer.grid[row, 0].background
    outer.write("qback\r")
    wait_for(outer) { |screen| screen.lines.count("back") == 2 }
    assert outer.grid.cursor_visible
  ensure
    outer&.close
  end

  def test_console_copies_rows_and_passes_on_what_programs_copy
    copied = []
    outer = console("seq 1 50; printf '\\033]52;c;aGk=\\a'; cat", copied) { |screen| screen.lines.include?("50") }
    wait_for(outer) { copied.any? }
    outer.write("\x1d/33\rvjj")
    wait_for(outer) { |screen| screen.lines[4].include?("y copy") }
    outer.write("y")
    wait_for(outer) { |screen| screen.lines[4].include?("Copied 3 lines") }
    assert_equal ["hi", "33\n34\n35"], copied
  ensure
    outer&.close
  end

  def test_console_goes_to_a_command_and_copies_its_output
    copied = []
    program = "printf '\\033]133;A\\a$ \\033]133;B\\amake\\n\\033]133;C\\aoops\\nfailed\\n\\033]133;D;2\\a'; seq 1 50; cat"
    outer = console(program, copied) { |screen| screen.lines.include?("50") }
    outer.write("\x1d[{")
    wait_for(outer) { |screen| screen.lines[4].include?("$ make (exit 2)") && screen.lines.first == "$ make" }
    outer.write("oy")
    wait_for(outer) { copied.any? }
    assert_equal ["oops\nfailed"], copied
  ensure
    outer&.close
  end

  def test_console_marks_tabs_with_news
    settings('{"profiles": {"default": {"command": ["cat"]}}}')
    outer = console("sleep 2; echo done; sleep 2; printf '\\a'; sleep 30") { |screen| screen.alternate? }
    outer.write("\x1dc")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" 1 command  2 default") }
    wait_for(outer) { |screen| screen.lines[4].start_with?(" 1 command*  2 default") }
    wait_for(outer) { |screen| screen.lines[4].start_with?(" 1 command!  2 default") }
    outer.write("\x1d1")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" 1 command  2 default") }
  ensure
    outer&.close
  end

  def test_console_sends_the_prefix_key_on_request_and_inside_pastes
    outer = console("stty raw -echo; printf '\\033[?2004hready\\r\\n'; cat -v") { |screen| screen.lines[0] == "ready" }
    outer.write("a\x1d\x1db\e[200~c\x1dn\e[201~d")
    wait_for(outer) { |screen| screen.lines[1].end_with?("d") }
    assert_equal "a^]b^[[200~c^]n^[[201~d", outer.grid.lines[1]
    outer.write("\x1d")
    wait_for(outer) { |screen| screen.lines[4].include?("c new") }
    refute outer.vt.modes[2004]
  ensure
    outer&.close
  end

  def test_console_passes_on_the_cursor_style_keyboard_mode_and_bell
    outer = console("printf '\\033[5 q\\033[>1u\\a>'; sleep 30") { |screen| screen.lines[0] == ">" }
    assert_equal [:bar, true, true, 1], [outer.grid.cursor_shape, outer.grid.cursor_blink, outer.vt.disambiguate_keys?, outer.vt.bell_count]
  ensure
    outer&.close
  end

  def test_programs_in_the_console_learn_the_colors_of_the_outer_terminal
    program = "stty raw -echo; printf '\\033[?2031h\\033]11;?\\a\\033]4;1;?\\a'; cat -v"
    outer = console(program, theme: {background: [16, 32, 48], 1 => [1, 2, 3]}) { |screen| screen.lines[1].end_with?("0303^[\\") }
    assert_equal "^[]11;rgb:1010/2020/3030^[\\^[]4;1;rgb:0101/0202/0303^[\\", outer.grid.lines.join

    outer.vt.theme = {background: [250, 250, 250]}
    outer.write("typed")
    wait_for(outer) { |screen| screen.lines.join.include?("^[[?997;2n") && screen.lines.join.include?("typed") }
    refute_match(/fafa|\?6/, outer.grid.lines.join)
  ensure
    outer&.close
  end

  def test_console_draws_the_colors_that_programs_change
    program = "printf '\\033]4;1;#010203\\a\\033]11;#102030\\a\\033]12;#405060\\a\\033[31mred\\033[32mgreen'; read line; " \
      "printf '\\033]104\\a\\033]111\\a\\033]112\\a'; sleep 30"
    outer = console(program) { |screen| screen.lines[0] == "redgreen" }
    red, green, blank = [0, 3, 30].map { |column| outer.grid.cells[0][column] }
    assert_equal [[1, 2, 3], [16, 32, 48]], [red.foreground, red.background]
    assert_equal [2, [16, 32, 48], [16, 32, 48]], [green.foreground, green.background, blank.background]
    assert_equal [[16, 32, 48], [64, 80, 96]], [outer.grid.cells[4][39].background, outer.vt.color(:cursor)]

    outer.write("\r")
    wait_for(outer) { |screen| screen.cells[4][39].background.nil? }
    assert_equal [1, nil, nil], [outer.grid.cells[0][0].foreground, outer.grid.cells[0][0].background, outer.vt.color(:cursor)]
  ensure
    outer&.close
  end

  def test_console_prefix_can_be_changed_or_turned_off
    settings('{"console": {"prefix": "ctrl+a"}}')
    outer = console("cat") { |screen| screen.alternate? }
    outer.write("\x01")
    wait_for(outer) { |screen| screen.lines[4].include?("c new") }
    settings('{"console": {"prefix": "alt+x"}}')
    output, status = yildun("--headless", "--command", "true")
    refute_predicate status, :success?
    assert_equal "yildun: invalid settings: console.prefix must look like \"ctrl+]\"\n", output
  ensure
    outer&.close
  end

  private

  def settings(text)
    FileUtils.mkdir_p(File.join(@config, "yildun"))
    File.write(File.join(@config, "yildun", "settings.jsonc"), text)
  end

  def command = [RbConfig.ruby, "-W0", "-I#{File.join(ROOT, 'lib')}", File.join(ROOT, "exe", "yildun")]

  def yildun(*arguments)
    Open3.capture2e({"XDG_CONFIG_HOME" => @config, "RUBYOPT" => nil}, *command, *arguments, stdin_data: "")
  end

  def console(program, copied = [], theme: {}, &ready)
    outer = Tarazed::PTY.new(command: [*command, "--command", program], columns: 40, rows: 5,
      env: {"XDG_CONFIG_HOME" => @config, "RUBYOPT" => nil})
    outer.vt.on_clipboard = ->(text) { copied << text }
    outer.vt.theme = theme
    wait_for(outer, &ready)
    outer
  end

  def wait_for(outer)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
    until yield(outer.grid)
      flunk("console did not reach the expected state:\n#{outer.grid.text}") if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      break unless outer.read(timeout: 0.05)
    end
  end
end
