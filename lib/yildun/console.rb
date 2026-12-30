# frozen_string_literal: true

require "io/console"

module Yildun
  class Console
    # The outer terminal encodes keys, mouse events, and pastes, so it has to know what the program asked for.
    INPUT_MODES = [1, 1000, 1002, 1003, 1004, 1006, 2004].freeze
    ATTRIBUTES = {bold: 1, dim: 2, italic: 3, blink: 5, inverse: 7, hidden: 8, strikethrough: 9}.freeze
    COLORS = Tarazed::Palette.new
    private_constant :INPUT_MODES, :ATTRIBUTES, :COLORS

    CURSOR_SHAPES = {block: 1, underline: 3, bar: 5}.freeze
    FRAME_SECONDS = 1.0 / 60
    HINT = "c new  n/p next/previous  1-9 select  x close  [ scroll  / search"
    KEY = /\e\[[0-9;]*[A-Za-z~]|\eO.|./mn
    # Every terminal answers the last question, which ends the wait for the ones that it ignores.
    COLOR_QUESTIONS = "#{(0..15).map { |index| "\e]4;#{index};?\e\\" }.join}\e]10;?\e\\\e]11;?\e\\\e]12;?\e\\\e[c"
    COLOR_ANSWER = %r{\e\](?:4;(\d{1,2})|1([012]));rgba?:(\h{1,4})/(\h{1,4})/(\h{1,4})(?:/\h{1,4})?(?:\a|\e\\)}n
    LAST_ANSWER = /\e\[\?[\d;]*c/n
    PARTIAL_ANSWER = %r{\e(?:\][\d;]*r?g?b?a?:?[\h/]*\e?|\[(?:\?[\d;]*)?)?\z}n
    KEY_START = /\A\e\[?\z/n
    SCHEME_CHANGE = /\e\[\?997;[12]n/n
    ANSWER_SECONDS = 0.3
    private_constant :CURSOR_SHAPES, :FRAME_SECONDS, :HINT, :KEY, :COLOR_QUESTIONS, :COLOR_ANSWER, :LAST_ANSWER,
      :PARTIAL_ANSWER, :KEY_START, :SCHEME_CHANGE, :ANSWER_SECONDS

    # Accepts an App, or a single Terminal, which has no tabs.
    def initialize(target, input: $stdin, output: $stdout)
      @app = target if target.respond_to?(:active_terminal)
      @single, @input, @output = target, input, output
      @prefix, @prefix_name = parse_prefix(@app.settings.fetch("console").to_h["prefix"]) if @app
    end

    def run
      return render unless @input.tty? && @output.tty? && @input.respond_to?(:raw)

      @input.raw do
        @output.write("\e[?1049h\e[2J")
        @drawn, @modes, @size, @changed, @drawn_at = [], {}, nil, true, 0
        @bells, @marks = {}, {}
        connect(terminal)
        resize
        learn_colors
        loop do
          @changed = true if resize
          received = pump
          break unless reap
          draw if @changed && !waiting_for_frame?
          next unless IO.select([@input], nil, nil, received ? 0 : 0.02)

          receive(take_answers(@input.read_nonblock(4096)))
          break if @closed
        rescue IO::WaitReadable
          retry
        rescue EOFError, Errno::EIO
          break
        end
      ensure
        enabled = INPUT_MODES.select { |mode| @modes&.fetch(mode, false) }
        @output.write(enabled.map { |mode| "\e[?#{mode}l" }.join)
        @output.write("\e[?2031l")
        @output.write("\e[<u") if @keyboard
        @output.write("\e[0 q") if @cursor_style.to_i.positive?
        @output.write("\e]112\a") if @cursor_color
        @output.write("\e[0m\e[?25h\e[?1049l")
        @output.flush
      end
    end

    def render
      @output.write("\e[H")
      terminal.screen.lines.each { |line| @output.write("\e[2K#{line}\r\n") }
      @output.flush
    end

    private

    def terminal = @app ? @app.active_terminal : @single
    def tabs = @app ? @app.tabs : []

    def pump
      received = terminal.pump(timeout: 0.02)
      active = tabs.reject { |tab| tab.terminal.equal?(terminal) || !tab.terminal.pump }
      bells = tabs.to_h { |tab| [tab, tab.terminal.session.vt.bell_count] }
      rung = tabs.select { |tab| bells[tab] > @bells.fetch(tab, 0) }
      @output.write("\a") if rung.any?
      @bells = bells
      @changed = true if received
      mark_tabs(active, rung)
      received
    end

    # Shows which tabs wrote output or rang the bell since they were last in view.
    def mark_tabs(active, rung)
      active = [] if Process.clock_gettime(Process::CLOCK_MONOTONIC) - @laid_out_at < 0.5 # shells redraw their prompt
      marks = active.to_h { |tab| [tab, "*"] }.merge(@marks, rung.to_h { |tab| [tab, "!"] })
      marks = marks.select { |tab, _| tabs.include?(tab) && !tab.terminal.equal?(terminal) }
      @changed = true if marks != @marks
      @marks = marks
    end

    # Programs copy through the outer terminal, which decides whether to allow it.
    def connect(terminal)
      terminal.session.vt.on_clipboard = method(:copy)
      terminal.session.vt.theme = @theme if @theme
    end

    # Programs ask for the colors to choose a light or dark scheme, often before anything else.
    def learn_colors
      @output.write("\e[?2031h")
      ask_colors
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ANSWER_SECONDS
      typed = +"".b
      while @answers && (left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
        typed << take_answers(@input.readpartial(4096)) if IO.select([@input], nil, nil, left)
      end
      # Late answers still count, but a terminal without any must not hold back the Escape key.
      @late = !@answers.nil?
      typed << @partial.slice!(KEY_START).to_s if @late
    rescue EOFError, Errno::EIO
      nil # The loop meets the end of the input again.
    ensure
      receive(typed) unless typed.to_s.empty?
    end

    def ask_colors
      @answers, @partial, @late = {}, +"".b, false
      @output.write(COLOR_QUESTIONS)
      @output.flush
    end

    # Returns the input without what the outer terminal says about its colors.
    def take_answers(bytes)
      ask_colors if bytes.gsub!(SCHEME_CHANGE, "")
      return bytes unless @answers

      bytes = @partial + bytes
      bytes.gsub!(COLOR_ANSWER) do
        name = $1 ? $1.to_i : %i[foreground background cursor][$2.to_i]
        @answers[name] = [$3, $4, $5].map { |part| (part.hex * 255.0 / (16**part.length - 1)).round }
        ""
      end
      if bytes.sub!(LAST_ANSWER, "")
        @theme, @answers = @answers, nil
        (@app ? tabs.map(&:terminal) : [@single]).each { |item| item.session.vt.theme = @theme }
        return bytes
      end
      @partial = bytes.slice!(PARTIAL_ANSWER) || +"".b
      bytes << @partial.slice!(KEY_START).to_s if @late
      bytes
    end

    def copy(text)
      @output.write("\e]52;c;#{[text].pack("m0")}\a")
      @output.flush
    end

    # Closes the tabs whose program has ended. The last one stays open so that its status can be read.
    def reap
      return terminal.session.alive? if tabs.length < 2

      ended = tabs.reject { |tab| tab.terminal.session.alive? }
      ended.each { |tab| close_tab(tab) if tabs.length > 1 }
      ended.empty? || terminal.session.alive?
    end

    def close_tab(tab)
      leave_view if tab.equal?(@app.active_tab)
      return @closed = true.tap { tab.close } if tabs.length == 1

      @app.close(tab)
      @changed = true
      layout
    end

    # Programs that redraw in one piece ask for the screen to stay still until they finish.
    def waiting_for_frame?
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      now - @drawn_at < (terminal.session.vt.synchronized? ? 0.15 : FRAME_SECONDS)
    end

    def receive(bytes)
      @changed = true
      until bytes.empty?
        if @prefixed then bytes = run_command(bytes)
        elsif @view then bytes = control_view(bytes)
        else
          @message = nil
          before, prefix, after = split_prefix(bytes)
          terminal.input(before) unless before.empty?
          @prefixed = true if prefix
          bytes = after
        end
      end
    end

    # Pasted text may contain the prefix byte.
    def split_prefix(bytes)
      return [bytes, nil, ""] unless @prefix

      offset = 0
      while (match = /\e\[20[01]~|#{@prefix}/n.match(bytes, offset))
        case match[0]
        when "\e[200~" then @pasting = true
        when "\e[201~" then @pasting = false
        else return [match.pre_match, match[0], match.post_match] unless @pasting
        end
        offset = match.end(0)
      end
      [bytes, nil, ""]
    end

    def run_command(bytes)
      @prefixed = false
      key = bytes[/\A#{@prefix}/n]
      if key
        terminal.input(key)
        return bytes.byteslice(key.bytesize..)
      end

      key = bytes[KEY]
      case key
      when "c" then open_tab
      when "n" then @app.next_tab
      when "p" then @app.previous_tab
      when "1".."9" then @app.select(key.to_i - 1)
      when "x" then close_tab(@app.active_tab)
      when "[" then open_view
      when "/" then open_view.then { @typed = +"".b }
      end
      bytes.byteslice(key.bytesize..)
    end

    def open_tab
      @app.open_tab_here(columns: @size[1], rows: @size[0])
      connect(terminal)
      layout
    rescue ArgumentError, SystemCallError => error
      @message = error.message
    end

    def open_view = @view = ScrollView.new(terminal.screen, height: view_height, commands: terminal.method(:commands))
    def view_height = [@size[0] - 1, 1].max
    def leave_view = @view = @typed = nil

    def control_view(bytes)
      key = bytes[KEY]
      @typed ? type_query(key) : scroll_view(key)
      bytes.byteslice(key.bytesize..)
    end

    def type_query(key)
      case key
      when "\r", "\n"
        @view.search(typed_query)
        @typed = nil
      when "\e", "\x03" then @typed = nil
      when "\x7f", "\b" then @typed = typed_query.chop.b
      when "\x15" then @typed = +"".b
      else @typed << key if key.bytesize == 1 && key.ord >= 32
      end
    end

    def typed_query = @typed.dup.force_encoding(Encoding::UTF_8).scrub("")

    def scroll_view(key)
      case key
      when "k", "\e[A", "\eOA" then @view.scroll(-1)
      when "j", "\e[B", "\eOB" then @view.scroll(1)
      when "b", "\x02", "\e[5~" then @view.page(-1)
      when "f", " ", "\x06", "\e[6~" then @view.page(1)
      when "g", "\e[H", "\eOH", "\e[1~" then @view.to_start
      when "G", "\e[F", "\eOF", "\e[4~" then @view.to_end
      when "n" then @view.older_match
      when "N" then @view.newer_match
      when "/" then @typed = +"".b
      when "{" then @view.older_command
      when "}" then @view.newer_command
      when "o" then @view.select_output
      when "v" then @view.selecting? ? @view.clear_selection : @view.start_selection
      when "y" then copy_selection
      when "\e" then @view.selecting? ? @view.clear_selection : leave_view
      when "q", "\x03" then leave_view
      end
    end

    def copy_selection
      return unless @view.selecting?

      text = @view.selected_text
      copy(text) unless text.empty?
      count = text.empty? ? 0 : text.count("\n") + 1
      @message = "Copied #{count} #{count == 1 ? "line" : "lines"}"
      leave_view
    end

    def draw
      screen = terminal.screen
      @colors = Hash.new { |colors, name| colors[name] = changed_color(name) }
      height, columns = @size
      status = status_row(columns)
      rows = (@view ? @view.rows : screen.cells).first(status ? height - 1 : height).map { |cells| styled_row(fit(cells, columns), columns) }
      rows.fill("\e[0m\e[K", rows.length...(height - 1)) << status if status
      changed = rows.each_index.reject { |index| rows[index] == @drawn[index] }
      cursor = [screen.cursor_x, screen.cursor_y, screen.cursor_visible && !@view && screen.cursor_y < (status ? height - 1 : height)]
      modes = mode_changes
      @changed, @drawn_at = false, Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return if changed.empty? && modes.empty? && cursor == @cursor

      bytes = +"\e[?25l#{modes}"
      changed.each { |index| bytes << "\e[#{index + 1};1H#{rows[index]}" }
      bytes << "\e[#{cursor[1] + 1};#{cursor[0] + 1}H"
      bytes << "\e[?25h" if cursor[2]
      @output.write(bytes)
      @output.flush
      @drawn, @cursor = rows, cursor
    end

    # Rows from before a resize can be wider than the console.
    def fit(cells, columns) = cells.length > columns ? cells.first(columns) : cells

    def status_row(columns)
      text = if @message then " #{@message}"
      elsif @prefixed then " #{HINT}  #{@prefix_name} send it"
      elsif @typed then " Search: #{typed_query}"
      elsif @view&.selecting? then " #{@view.status}  y copy  Esc cancel"
      elsif @view then " #{@view.status}  / search  n/N match  {} command  o output  v select  q close"
      elsif tabs.length < 2 then return
      else return tab_row(columns)
      end
      "\e[0;7m#{clip(text, columns)}\e[0m\e[K"
    end

    def tab_row(columns)
      row, used = +"\e[0m", 0
      tabs.each_with_index do |tab, index|
        title = tab.terminal.session.vt.title.to_s
        label = clip(" #{index + 1} #{title.empty? ? tab.title : title}#{@marks[tab]} ", [columns - used, 24].min)
        used += text_width(label)
        row << (index == @app.active_index ? "\e[7m#{label}\e[0m" : label)
      end
      row << (used < columns ? "\e[K" : "")
    end

    # Titles and messages can come from program output.
    def clip(text, columns)
      width = 0
      text.scrub("").gsub(/[[:cntrl:]]/, "").each_char.take_while { |char| (width += Tarazed::Grid.width(char)) <= columns }.join
    end

    def text_width(text) = text.each_char.sum { |char| Tarazed::Grid.width(char) }

    # Turning a mouse mode off can cancel the one that replaced it, so the disabled modes go first.
    # The console reads the keys itself while a view or the prefix is open.
    def mode_changes
      vt = terminal.session.vt
      own_keys = @view || @prefixed
      wanted = INPUT_MODES.to_h { |mode| [mode, !own_keys && vt.modes[mode] ? true : false] }
      changed = wanted.reject { |mode, enabled| enabled == @modes.fetch(mode, false) }
      @modes = wanted
      bytes = changed.sort_by { |_, enabled| enabled ? 1 : 0 }.map { |mode, enabled| "\e[?#{mode}#{enabled ? 'h' : 'l'}" }.join
      keyboard = !own_keys && vt.disambiguate_keys?
      bytes << (keyboard ? "\e[>1u" : "\e[<u") if keyboard != (@keyboard || false)
      style = cursor_style(vt.grid)
      bytes << "\e[#{style} q" if style != @cursor_style.to_i
      cursor_color = @colors[:cursor]
      bytes << (cursor_color ? format("\e]12;#%02x%02x%02x\a", *cursor_color) : "\e]112\a") if cursor_color != @cursor_color
      @keyboard, @cursor_style, @cursor_color = keyboard, style, cursor_color
      bytes
    end

    # The color that the program of the current tab gave a palette entry. Nil leaves it to the outer terminal.
    def changed_color(name)
      vt = terminal.session.vt
      color = vt.color(name)
      color unless color == (vt.theme[name] || COLORS[name])
    end

    def cursor_style(screen)
      shape = CURSOR_SHAPES[screen.cursor_shape] or return 0
      shape + (screen.cursor_blink ? 0 : 1)
    end

    def parse_prefix(name)
      return if name.nil?

      key = name.to_s[/\Actrl\+([a-z\[\]\\^_])\z/i, 1]
      raise ArgumentError, "invalid settings: console.prefix must look like \"ctrl+]\"" if key.nil? || "[im".include?(key.downcase)

      code = key.downcase.ord
      ["(?:#{Regexp.escape((code & 0x1f).chr)}|\\e\\[#{code};5u)", "Ctrl+#{key.upcase}"]
    end

    def styled_row(cells, columns)
      length = @colors[:background] ? cells.length : cells.rindex { |cell| !blank?(cell) }.to_i + 1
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
      row << "\e[0m\e[K" if length < columns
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
      codes << color(cell.foreground || @colors[:foreground], 30) << color(cell.background || @colors[:background], 40)
      codes << color(attributes[:underline_color], 50)
      codes.compact.join(";")
    end

    def color(value, base)
      value = @colors[value] || value if value.is_a?(Integer)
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
      size = @output.winsize
      size = @size || [24, 80] unless size.all?(&:positive?) # serial lines and some containers have no size
      return if @size == size

      @size = size
      @drawn = []
      layout
      true
    rescue SystemCallError, NoMethodError
      false
    end

    # The tab bar takes the last row.
    def layout
      @laid_out_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      rows = [@size[0] - (tabs.length > 1 ? 1 : 0), 1].max
      (@app ? tabs.map(&:terminal) : [@single]).each { |item| item.resize(columns: @size[1], rows: rows) }
      @view.height = view_height if @view
    end
  end
end
