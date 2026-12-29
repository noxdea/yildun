# frozen_string_literal: true

tarazed_path = ENV["TARAZED_PATH"]
tarazed_root = File.expand_path("..", __dir__)
tarazed_path ? require(File.expand_path("lib/tarazed", File.expand_path(tarazed_path, tarazed_root))) : require("tarazed")

module Yildun
  class Terminal
    attr_reader :session

    def initialize(command:, env: {}, cwd: Dir.pwd, columns: 80, rows: 24, scrollback_limit: 10_000, session: nil)
      @session = session || Tarazed::Session.new(command: command, env: env, cwd: cwd, columns: columns, rows: rows,
        scrollback_limit: scrollback_limit)
    end

    def screen = @session.screen
    def cwd = @session.cwd
    def commands = @session.commands
    def failed_commands = commands.select { |command| command.exit_status != 0 }
    def input(bytes) = @session.input(bytes)
    def paste(text) = @session.paste(text)
    def key(name, **modifiers) = @session.key(name, **modifiers)
    def mouse(**event) = @session.mouse(**event)
    def pump(timeout: 0) = @session.pump(timeout: timeout)
    def resize(columns:, rows:) = @session.resize(columns: columns, rows: rows)
    def focus(active:) = @session.vt.focus(active: active)
    def search(query, regex: false)
      return screen.search(query, regex: regex) if screen.respond_to?(:search)

      matcher = regex ? Regexp.new(query.to_s) : query.to_s
      screen.lines.each_with_index.filter_map do |text, index|
        match = regex ? matcher.match(text) : text.index(matcher)
        next unless match

        range = match.is_a?(MatchData) ? match.begin(0)...match.end(0) : match...(match + matcher.length)
        {index: index, text: text, range: range}.freeze
      end.freeze
    rescue RegexpError => error
      raise ArgumentError, "invalid search pattern: #{error.message}"
    end

    def previous_command
      @command_index = [(@command_index || commands.length) - 1, 0].max
      commands[@command_index]
    end

    def next_command
      @command_index = [(@command_index || -1) + 1, commands.length - 1].min
      commands[@command_index]
    end

    def last_command = commands.last

    def command_output(command)
      range = command&.output_range
      return "" unless range

      # Commands record absolute history rows, while selections count from the oldest retained row.
      evicted = screen.scrollback.total - screen.scrollback.length
      # The last row is the one of the next prompt.
      first, last = [range.begin, evicted].max, range.end - 1
      return "" if last < first

      screen.selection([0, first - evicted], [screen.columns, last - evicted], history: true)
    end

    alias copy_command_output command_output

    def selection(start, finish, history: false) = screen.selection(start, finish, history: history)

    def search_commands(query, regex: false)
      matcher = regex ? Regexp.new(query.to_s) : query.to_s.downcase
      commands.select do |command|
        input = command.input.to_s
        regex ? matcher.match?(input) : input.downcase.include?(matcher)
      end
    rescue RegexpError => error
      raise ArgumentError, "invalid search pattern: #{error.message}"
    end

    def close = @session.close
  end
end
