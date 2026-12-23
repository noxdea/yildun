# frozen_string_literal: true

require "io/console"

module Yildun
  class Console
    # The outer terminal encodes keys, mouse events, and pastes, so it has to know what the program asked for.
    INPUT_MODES = [1, 1000, 1002, 1003, 1004, 1006, 2004].freeze
    ATTRIBUTES = {bold: 1, dim: 2, italic: 3, blink: 5, inverse: 7, hidden: 8, strikethrough: 9}.freeze
    private_constant :INPUT_MODES, :ATTRIBUTES

    def initialize(terminal, input: $stdin, output: $stdout)
      @terminal, @input, @output = terminal, input, output
    end

    def run
      return render unless @input.tty? && @output.tty? && @input.respond_to?(:raw)

      @input.raw do
        @output.write("\e[?1049h\e[2J")
        @drawn, @modes, @size = [], {}, nil
        loop do
          resized = resize
          draw if @terminal.pump(timeout: 0.02) || resized
          break unless @terminal.session.alive?
          next unless IO.select([@input], nil, nil, 0.02)

          @terminal.input(@input.read_nonblock(4096))
        rescue IO::WaitReadable
          retry
        rescue EOFError, Errno::EIO
          break
        end
      ensure
        enabled = INPUT_MODES.select { |mode| @modes&.fetch(mode, false) }
        @output.write(enabled.map { |mode| "\e[?#{mode}l" }.join, "\e[0m\e[?25h\e[?1049l")
        @output.flush
      end
    end

    def render
      @output.write("\e[H")
      @terminal.screen.lines.each { |line| @output.write("\e[2K#{line}\r\n") }
      @output.flush
    end

    private

    def draw
      screen = @terminal.screen
      rows = screen.cells.map { |cells| styled_row(cells) }
      changed = rows.each_index.reject { |index| rows[index] == @drawn[index] }
      cursor = [screen.cursor_x, screen.cursor_y, screen.cursor_visible]
      modes = mode_changes
      return if changed.empty? && modes.empty? && cursor == @cursor

      bytes = +"\e[?25l#{modes}"
      changed.each { |index| bytes << "\e[#{index + 1};1H#{rows[index]}" }
      bytes << "\e[#{cursor[1] + 1};#{cursor[0] + 1}H"
      bytes << "\e[?25h" if cursor[2]
      @output.write(bytes)
      @output.flush
      @drawn, @cursor = rows, cursor
    end

    # Turning a mouse mode off can cancel the one that replaced it, so the disabled modes go first.
    def mode_changes
      wanted = INPUT_MODES.to_h { |mode| [mode, @terminal.session.vt.modes[mode] ? true : false] }
      changed = wanted.reject { |mode, enabled| enabled == @modes.fetch(mode, false) }
      @modes = wanted
      changed.sort_by { |_, enabled| enabled ? 1 : 0 }.map { |mode, enabled| "\e[?#{mode}#{enabled ? 'h' : 'l'}" }.join
    end

    def styled_row(cells)
      length = cells.rindex { |cell| !blank?(cell) }.to_i + 1
      style = link = previous = nil
      row = +"\e[0m"
      cells.first(length).each do |cell|
        next if cell.width.zero?

        unless previous && same_style?(cell, previous)
          previous = cell
          if link != (target = safe_link(cell.hyperlink))
            row << "\e]8;;#{target}\e\\"
            link = target
          end
          if style != (codes = style_codes(cell))
            row << "\e[#{codes}m"
            style = codes
          end
        end
        row << cell.text
      end
      row << "\e]8;;\e\\" if link
      row << "\e[0m\e[K" if length < cells.length
      row
    end

    def blank?(cell)
      cell.text == " " && cell.background.nil? && cell.attributes.empty? && cell.hyperlink.nil?
    end

    def same_style?(cell, other)
      cell.foreground == other.foreground && cell.background == other.background &&
        cell.attributes == other.attributes && cell.hyperlink == other.hyperlink
    end

    def style_codes(cell)
      attributes = cell.attributes
      codes = ["0"]
      ATTRIBUTES.each { |name, code| codes << code if attributes[name] } unless attributes.empty?
      underline = attributes[:underline].to_i
      codes << (underline == 1 ? "4" : "4:#{underline}") if underline.positive?
      codes << color(cell.foreground, 30) << color(cell.background, 40) << color(attributes[:underline_color], 50)
      codes.compact.join(";")
    end

    def color(value, base)
      case value
      when Array then "#{base + 8};2;#{value.join(";")}"
      when Integer
        return "#{base + value}" if value < 8 && base < 50
        return "#{base + 52 + value}" if value < 16 && base < 50

        "#{base + 8};5;#{value}"
      end
    end

    # The address comes from program output and must not carry control characters to the outer terminal.
    def safe_link(url) = (url if url&.match?(/\A[!-~]+\z/))

    def resize
      rows, columns = @output.winsize
      return if @size == [rows, columns] || !rows.positive? || !columns.positive?

      @size = [rows, columns]
      @drawn = []
      @terminal.resize(columns: columns, rows: rows)
      true
    rescue SystemCallError, NoMethodError
      false
    end
  end
end
