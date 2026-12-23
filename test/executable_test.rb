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
    FileUtils.mkdir_p(File.join(@config, "yildun"))
    File.write(File.join(@config, "yildun", "settings.jsonc"),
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

  private

  def command = [RbConfig.ruby, "-W0", "-I#{File.join(ROOT, 'lib')}", File.join(ROOT, "exe", "yildun")]

  def yildun(*arguments)
    Open3.capture2e({"XDG_CONFIG_HOME" => @config, "RUBYOPT" => nil}, *command, *arguments, stdin_data: "")
  end

  def console(program, &ready)
    outer = Tarazed::PTY.new(command: [*command, "--command", program], columns: 20, rows: 5,
      env: {"XDG_CONFIG_HOME" => @config, "RUBYOPT" => nil})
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
