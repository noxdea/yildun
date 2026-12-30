# frozen_string_literal: true

require_relative "test_helper"
require "io/console"
require "open3"
require "pty" unless Gem.win_platform?
require "rbconfig"
require "tmpdir"

class ExecutableTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def setup
    skip "uses POSIX shell commands" if Gem.win_platform?
    @config = Dir.mktmpdir
  end

  def teardown
    [@reader, @writer].compact.each(&:close)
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
    refute outer.vt.disambiguate_keys?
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
    nil while outer.read(timeout: 1)
    assert_equal "", outer.grid.text.strip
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
    settings('{"profiles": {"default": {"command": ["sh", "-c", "printf \'\\\\033]52;c;bmV3\\\\a\'; cat"]}}}')
    outer = console("seq 1 50; printf '\\033]52;c;aGk=\\a'; cat", copied) { |screen| screen.lines.include?("50") }
    wait_for(outer) { copied.any? }
    outer.write("\x1d/33\rvjj")
    wait_for(outer) { |screen| screen.lines[4].include?("y copy") }
    outer.write("y")
    wait_for(outer) { |screen| screen.lines[4].include?("Copied 3 lines") }
    assert_equal ["hi", "33\n34\n35"], copied
    outer.write("\x1dc")
    wait_for(outer) { copied.length == 3 }
    assert_equal "new", copied.last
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
    outer = console("printf '\\033[5 q\\033[>1u\\a\\033[?25l>'; sleep 30") { |screen| screen.lines[0] == ">" }
    assert_equal [:bar, true, true, 1], [outer.grid.cursor_shape, outer.grid.cursor_blink, outer.vt.disambiguate_keys?, outer.vt.bell_count]
    refute outer.grid.cursor_visible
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

  def test_console_starts_in_a_terminal_that_reports_no_size
    plain_console("stty size; sleep 30", size: nil) { |screen| screen.lines[0] == "24 80" }
  end

  def test_console_shows_what_a_terminal_would_show
    # The last row has no link, although the one above it ends with one.
    text = "\e[1mb\e[0;2md\e[0;3mi\e[0;5mk\e[0;7mv\e[0;8mh\e[0;9ms\e[0m \e[4mu\e[4:2mu\e[4:3mu\e[4:4mu\e[4:5mu\e[58;5;9mu\e[58;2;1;2;3mu\e[0m\r\n" \
      "#{[0, 7, 8, 15, 16, 255].map { |color| "\e[38;5;#{color}mf\e[0;48;5;#{color}mb\e[0m" }.join}\e[38;2;9;8;7mr\e[48;2;1;2;3mg\e[0m b\r\n" \
      "\e]8;;http://a.test\e\\a\e]8;;http://b.test\e\\b\e]8;;\e\\c 日本\e[41m語\e[0m\r\n" \
      "\e]8;;http://c.test\e\\\e[44m#{"x" * 40}\e]8;;\e\\\e[0;1mbold and\e[22m plain"
    File.binwrite(path = File.join(@config, "text"), text)
    expected = Tarazed::Grid.new(columns: 40, rows: 5)
    Tarazed::VT.new(expected).feed(text)
    outer = console("cat '#{path}'; sleep 30") { |screen| screen.lines[4].end_with?("plain") }
    expected.cells.zip(outer.grid.cells).each_with_index { |(cells, shown), row| assert_equal cells.map(&:to_h), shown.map(&:to_h), "row #{row}" }
  ensure
    outer&.close
  end

  def test_console_does_not_pass_on_addresses_with_other_characters_than_printable_ones
    outer = console("printf '\\033]8;;http://a.test/a b\\033\\\\link\\033]8;;\\033\\\\'; sleep 30") { |screen| screen.lines[0] == "link" }
    assert_nil outer.grid[0, 0].hyperlink
  ensure
    outer&.close
  end

  def test_console_takes_back_the_cursor_and_the_keyboard_when_it_ends
    outer = console("printf '\\033[4 q\\033[>1u\\033]12;#405060\\a>'; read line") { |screen| screen.lines[0] == ">" && screen.cursor_shape == :underline }
    assert_equal [false, true, true, [64, 80, 96]], [outer.grid.cursor_blink, outer.vt.modes[2031], outer.vt.disambiguate_keys?, outer.vt.color(:cursor)]
    outer.write("\r")
    wait_for(outer) { |screen| !screen.alternate? }
    assert_equal [nil, nil, false], [outer.grid.cursor_shape, outer.vt.color(:cursor), outer.vt.modes[2031] || false]
    outer.vt.feed("\e[?1049h")
    refute outer.vt.disambiguate_keys?
  ensure
    outer&.close
  end

  def test_console_works_with_a_terminal_that_answers_late_or_not_at_all
    program = "read line; echo got $line; stty raw -echo; head -c 1 | cat -v; head -c 3 | cat -v; head -c 1 | cat -v; " \
      "printf '\\033]11;?\\a\\033]4;1;?\\a'; cat -v"
    vt = plain_console(program, typed: "early\r") { |screen| screen.lines.include?("got early") }
    {"\e" => "^[", "\e[A" => "^[^[[A"}.each do |key, shown|
      @writer.write(key)
      wait_for_plain(vt) { |screen| screen.lines[2] == shown }
    end
    # An answer can come in pieces, and with one to four digits for each part.
    assert_equal "", written(vt, "\e]11;rgb:f/80", 0.3)
    @writer.write("/0000\a\e]4;1;rgba:12/34/56/78\e\\\e[?1;2cy")
    wait_for_plain(vt) { |screen| screen.text.delete("\n").end_with?("^[^[[Ay^[]11;rgb:ffff/8080/0000^[\\^[]4;1;rgb:1212/3434/5656^[\\") }

    # The console asks again when the colors change, and an answer can stop after its first byte.
    shown = vt.grid.text.delete("\n")
    assert_includes written(vt, "\e[?997;1n"), "\e]11;?"
    written(vt, "\e", 0.2)
    @writer.write("]11;rgb:0/0/0\a\e[?1;2cz")
    wait_for_plain(vt) { |screen| screen.text.delete("\n").end_with?("z") }
    assert_equal "#{shown}z", vt.grid.text.delete("\n")
  end

  def test_console_passes_on_an_escape_key_pressed_while_it_starts
    plain_console("stty raw -echo; cat -v", typed: "\e") { |screen| screen.text.include?("^[") }
  end

  def test_console_writes_only_what_changed
    vt = plain_console("stty raw -echo; printf 'one\\r\\ntwo\\033[?1000h'; head -c 1; printf '\\033[0m'; head -c 1; " \
      "printf '!\\033[?1000l\\033[?1002h'; head -c 1; printf '\\033[1;1H'; head -c 1; printf '\\033[?1002l\\033[?1000h'; sleep 30") { |screen| screen.lines[1] == "two" }
    written(vt, "", 0.5)
    assert_equal "", written(vt, "\0", 0.4)
    refute_match(/\e\[-?\d+ q/, @written)
    changed = written(vt, "\0")
    assert_includes changed, "\e[?1000l\e[?1002h"
    assert_equal ["\e[2;1H", "\e[2;5H"], changed.scan(/\e\[\d+;\d+H/)
    assert_equal ["\e[1;1H"], written(vt, "\0").scan(/\e\[\d+;\d+H/)
    # Turning off a mode that comes later in the list still goes first.
    assert_includes written(vt, "\0"), "\e[?1002l\e[?1000h"
  end

  def test_console_writes_codes_that_every_terminal_understands_and_keeps_the_last_column
    settings('{"profiles": {"default": {"command": ["cat"]}}}')
    vt = plain_console("printf '%022d\\033[4;92mab\\033[0m' 1; cat", size: [5, 22]) { |screen| screen.lines[1] == "ab" }
    assert_includes @written, "0;4;92mab"
    refute_includes @written, "1\e[0m\e[K"
    # Clearing the rest of a full row would take its last character away.
    assert_match(/2 default \e\[0m(?!\e\[K)/, written(vt, "\x1dc"))
    assert_equal " 1 command  2 default", vt.grid.lines[4]
  end

  def test_console_works_in_a_single_row
    settings('{"profiles": {"default": {"command": ["cat"]}}}')
    vt = plain_console('read x; printf "$(stty size)"; cat', size: [1, 40], typed: "\r") { |screen| screen.lines[0] == "1 40" }
    @writer.write("\x1dc")
    wait_for_plain(vt) { |screen| screen.lines[0] == " 1 command  2 default" }
    @writer.write("\x1d[")
    wait_for_plain(vt) { |screen| screen.lines[0].start_with?(" line 1/1  ") }
    @writer.write("q\x1dx")
    wait_for_plain(vt) { |screen| screen.lines[0] == "1 40" }
  end

  def test_console_shows_a_terminal_without_tabs_until_its_program_ends
    master, slave = PTY.open
    slave.winsize = [2, 10]
    terminal = Yildun::Terminal.new(command: ["sh", "-c", "printf hi; sleep 0.5"], columns: 10, rows: 2)
    console = Thread.new { Yildun::Console.new(terminal, input: slave, output: slave).run }
    vt = Tarazed::VT.new(Tarazed::Grid.new(columns: 10, rows: 2))
    deadline = clock + 15
    until console.join(0.01)
      vt.feed(master.readpartial(4096)) if IO.select([master], nil, nil, 0.05)
      shown ||= vt.grid.lines[0] == "hi"
      break if clock > deadline
    end
    assert_equal [true, false], [shown, console.alive?]
  ensure
    console&.kill&.join
    terminal&.close
    [master, slave].compact.each(&:close)
  end

  def test_console_closes_the_view_of_a_tab_whose_program_ends
    settings('{"profiles": {"default": {"command": ["sh", "-c", "sleep 1"]}}}')
    outer = console("printf first; cat") { |screen| screen.lines[0] == "first" }
    outer.write("\x1dc\x1d[")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" line ") }
    wait_for(outer) { |screen| screen.lines[0] == "first" && screen.lines[4].empty? }
    outer.write("typed\r")
    wait_for(outer) { |screen| screen.lines[1] == "typed" }
  ensure
    outer&.close
  end

  def test_an_app_opens_tabs_in_the_directory_of_the_current_one
    profile = Struct.new(:name, :command, :env, :cwd).new("cat", ["cat"], {}, File.realpath(@config))
    app = Yildun::App.new(profile: profile)
    tab = app.open_tab
    assert_equal [[app.tabs[1], app.tabs[1]], 2], [[tab, app.active_tab], app.tabs.length]
    app.select(0)
    assert_equal File.realpath(@config), app.open_tab_here.terminal.cwd
  ensure
    app&.tabs&.each(&:close)
  end

  def test_console_fits_the_titles_of_the_tabs_into_the_row
    settings('{"profiles": {"default": {"command": ["cat"]}}}')
    outer = console("printf '\\033]2;01234567890123456789\\346\\227\\245\\346\\234\\254\\a'; sleep 30") { |screen| screen.alternate? }
    outer.write("\x1dc\x1dc")
    wait_for(outer) { |screen| screen.lines[4] == " 1 01234567890123456789 2 default  3 def" }
    assert_equal [{}, {}, {inverse: true}, {inverse: true}], [0, 33, 34, 39].map { |column| outer.grid[4, column].attributes }
    outer.write("\x1dp")
    wait_for(outer) { |screen| screen[4, 23].attributes[:inverse] && screen[4, 34].attributes.empty? }
    outer.write("\x1dx")
    wait_for(outer) { |screen| screen.lines[4] == " 1 01234567890123456789 2 default" }
    outer.write("\x1dx")
    wait_for(outer) { |screen| screen.lines[4].empty? }
  ensure
    outer&.close
  end

  def test_console_shows_why_a_tab_did_not_open_until_the_next_key
    settings('{"profiles": {"default": {"command": ["/missing/program"]}}}')
    outer = console("cat") { |screen| screen.alternate? }
    outer.write("\x1dc")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" No such file or directory") }
    outer.write("a")
    wait_for(outer) { |screen| screen.lines[4].empty? && screen.lines[0] == "a" }
  ensure
    outer&.close
  end

  def test_console_edits_the_search_and_reports_what_it_copies
    outer = console("printf 'one\\n\\ntwo\\n'; cat", copied = []) { |screen| screen.lines[2] == "two" }
    status = lambda do |keys, text|
      outer.write(keys)
      wait_for(outer) { |screen| screen.lines[4].start_with?(text) }
    end
    status.call("\x1d/a b~\x7f日\x01\x1f\e[A !", " Search: a b日 !")
    status.call("\x7f\x7f\x7f\x7fc", " Search: a c")
    status.call("\x15x\b", " Search:  ".rstrip)
    status.call("\e", " line 2/5  / search")
    status.call("/one\x03", " line 2/5  / search")
    status.call("/one\r", ' line 1/5  "one" 1/1')
    status.call("yv", ' line 1/5  "one" 1/1  y copy  Esc cancel')
    status.call("\e", ' line 1/5  "one" 1/1  / search')
    status.call("vy", " Copied 1 line")
    status.call("\x1d[/two\rvky", " Copied 2 lines")
    status.call("\x1d[gvy", " Copied 0 lines")
    outer.write("\x1d[/two\rjv\x1b\x03typed\r")
    wait_for(outer) { |screen| screen.lines.count("typed") == 2 && screen.lines[4].empty? }
    assert_equal ["one", "\ntwo"], copied
  ensure
    outer&.close
  end

  def test_console_follows_the_size_of_its_terminal
    outer = console("seq 1 50; cat") { |screen| screen.lines.include?("50") }
    outer.write("\x1d[")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" line 48/51") }
    outer.resize(columns: 30, rows: 3)
    wait_for(outer) { |screen| screen.lines[2].start_with?(" line ") && screen.lines[1] == "49" }
    outer.write("G")
    wait_for(outer) { |screen| screen.lines[2].start_with?(" line 50/51") && screen.lines[0] == "50" }
  ensure
    outer&.close
  end

  def test_console_hides_the_cursor_below_its_own_row
    program = "stty raw -echo; printf '\\033[?1002h\\033[4;3H'; read -r line; printf '\\033[5;3H'; sleep 30"
    outer = console(program) { |screen| screen.cursor_y == 3 && screen.cursor_visible }
    outer.write("\x1d")
    wait_for(outer) { |screen| screen.lines[4].start_with?(" c new  n/p next/previous") }
    assert_equal [true, [2, 3], false], [outer.grid.cursor_visible, [outer.grid.cursor_x, outer.grid.cursor_y], outer.vt.modes[1002]]
    outer.write("?\n")
    wait_for(outer) { |screen| screen.cursor_y == 4 && screen.cursor_visible && screen.lines[4].empty? && outer.vt.modes[1002] }
    outer.write("\x1d")
    wait_for(outer) { |screen| !screen.cursor_visible }
  ensure
    outer&.close
  end

  def test_console_keys_move_the_view
    program = "printf '\\033]133;A\\a$ \\033]133;B\\aone\\n\\033]133;C\\ax1\\nx2\\n\\033]133;D;0\\a\\033]133;A\\a$ \\033]133;B\\atwo\\n\\033]133;C\\ax3\\n\\033]133;D;0\\a'; seq 6 50; printf end; cat"
    outer = console(program, copied = []) { |screen| screen.lines[4] == "end" }
    outer.write("\x1d[")
    # 51 rows: the console shows four of them above its own.
    top = lambda do |keys, line, more = ""|
      outer.write(keys)
      wait_for(outer) { |screen| screen.lines[4].start_with?(" line #{line}/51#{more}  ") }
    end
    [["", 48], ["k", 47], ["\e[A", 46], ["\eOA", 45], ["j", 46], ["\e[B", 47], ["\eOB", 48], ["b", 45], ["\x02", 42], ["\e[5~", 39],
      ["f", 42], [" ", 45], ["\x06", 48], ["g", 1], ["\e[6~", 4], ["G", 48], ["\e[H", 1], ["\e[F", 48], ["\eOH", 1], ["\eOF", 48],
      ["\e[1~", 1], ["\e[4~", 48], ["{", 4, "  $ two"], ["{", 1, "  $ one"], ["}", 4, "  $ two"], ["g", 1],
      ["/x\r", 1, %q(  "x" 2/3)], ["n", 1, %q(  "x" 1/3)], ["N", 1, %q(  "x" 2/3)], ["N", 3, %q(  "x" 3/3)]].each { |arguments| top.call(*arguments) }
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

  # A terminal that answers no questions. Collects what the console writes to it.
  def plain_console(program, size: [5, 40], typed: "", &ready)
    @reader, @writer, @pid = PTY.spawn({"XDG_CONFIG_HOME" => @config, "RUBYOPT" => nil}, *command, "--command", program)
    @reader.winsize = size if size
    @writer.write(typed)
    @written = +"".b
    vt = Tarazed::VT.new(Tarazed::Grid.new(columns: (size || [24, 80])[1], rows: (size || [24, 80])[0]))
    wait_for_plain(vt, &ready)
    vt
  end

  def wait_for_plain(vt)
    deadline = clock + 15
    until yield(vt.grid)
      flunk("console did not reach the expected state:\n#{vt.grid.text}\n#{@written.inspect}") if clock > deadline
      receive(vt, 0.05)
    end
  end

  def receive(vt, timeout)
    return unless IO.select([@reader], nil, nil, timeout)

    bytes = @reader.readpartial(4096)
    @written << bytes
    vt.feed(bytes)
  end

  # Returns what the console writes after the input, up to a moment of silence.
  def written(vt, input, wait = 10)
    start = @written.bytesize
    @writer.write(input)
    receive(vt, wait)
    nil while receive(vt, 0.2)
    @written.byteslice(start..)
  end

  def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  def wait_for(outer)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
    until yield(outer.grid)
      flunk("console did not reach the expected state:\n#{outer.grid.text}") if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      break unless outer.read(timeout: 0.05)
    end
  end
end
