# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class SettingsTest < Minitest::Test
  def test_jsonc_layers_merge_without_replacing_nested_defaults
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, <<~JSONC)
        {
          // comments are accepted
          "theme": "default",
          "font": {"size": 16,},
        }
      JSONC
      settings = Yildun::Settings.load(path)
      assert_equal "default", settings["theme"]
      assert_equal 16, settings["font"]["size"]
      assert_equal true, settings["font"]["ligatures"]
    end
  end

  def test_invalid_jsonc_is_reported
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, "{bad")
      assert_raises(ArgumentError) { Yildun::Settings.load(path) }
    end
  end

  def test_settings_must_be_an_object_and_may_start_with_a_byte_order_mark
    Dir.mktmpdir do |directory|
      path = File.join(directory, "settings.jsonc")
      File.write(path, "[1]")
      assert_raises(ArgumentError) { Yildun::Settings.load(path) }
      File.binwrite(path, "\xEF\xBB\xBF{\"theme\": \"default\"}")
      assert_equal "default", Yildun::Settings.load(path)["theme"]
    end
  end

  def test_session_state_ignores_documents_of_another_shape
    Dir.mktmpdir do |directory|
      path = File.join(directory, "session.json")
      ["[]", "{}", '{"tabs": 1}', "null", "{"].each do |content|
        File.write(path, content)
        assert_equal [], Yildun::SessionState.load(path), content
      end
    end
  end

  def test_comments_inside_strings_are_preserved
    settings = Yildun::Settings.new("url" => "https://example.test/a//b")
    assert_equal "https://example.test/a//b", settings["url"]

    parsed = Yildun::Settings.parse_jsonc('{"url":"https://example.test/a//b",}')
    assert_equal "https://example.test/a//b", parsed.fetch("url")
  end

  def test_jsonc_drops_comments_and_trailing_commas_but_leaves_strings_alone
    {
      "/* a * b / c */{/**/\"a\"/* \n */: 1/*/ x */}" => {"a" => 1},
      "// first\n{\"a\": 1} // last" => {"a" => 1},
      '{"a": "x, }", "b": [1, 2 , ], "c": "/* no */ // comment",}' => {"a" => "x, }", "b" => [1, 2], "c" => "/* no */ // comment"},
      '{"a": "say \"// hi, ]\" // \\\\", /* "b": 2, */ "c": 3}' => {"a" => 'say "// hi, ]" // \\', "c" => 3},
      "[\"\", 1, /*b*/ ]" => ["", 1],
      "[\"\\n\", 1, // no \"\n]" => ["\n", 1],
      "[1, //\n]" => [1],
      "[1,\n\t]" => [1]
    }.each { |text, value| assert_equal value, Yildun::Settings.parse_jsonc(text), text }

    ["{\"a\": 1 / 2}", "{\"a\": /1}", "{\"a\" * / 1}", "[1,,]", "[1] / 2"].each do |text|
      assert_raises(JSON::ParserError, text) { Yildun::Settings.parse_jsonc(text) }
    end
    messages = ["/*\n\n*/ {\n bad}", "// one\n// two\n {\n bad}", "\n\n {\n bad}"].map do |text|
      assert_raises(JSON::ParserError) { Yildun::Settings.parse_jsonc(text) }.message
    end
    assert_equal 1, messages.uniq.length, "comments keep the line numbers of errors"
  end

  def test_a_value_of_another_type_replaces_a_group_of_defaults
    settings = Yildun::Settings.new(font: "Menlo", theme: {name: "own"})
    assert_equal ["Menlo", {"name" => "own"}], [settings["font"], settings["theme"]]
  end

  def test_session_state_returns_what_was_saved
    Dir.mktmpdir do |directory|
      path = File.join(directory, "new", "state", "session.json")
      assert_equal [], Yildun::SessionState.load(path)
      terminal = Struct.new(:cwd)
      tabs = [Yildun::Tab.new(terminal.new("/tmp"), title: "shell"), Yildun::Tab.new(terminal.new("/home"))]
      Yildun::SessionState.save(path, tabs: tabs)
      assert_equal [{"title" => "shell", "cwd" => "/tmp"}, {"title" => "/home", "cwd" => "/home"}], Yildun::SessionState.load(path)
    end
  end

  def test_keymap_finds_commands_by_the_name_of_the_key
    keymap = Yildun::Keymap.new("cmd+t": "tab.new")
    assert_equal ["tab.new", nil], [keymap.command(:"cmd+t"), keymap.command("cmd+x")]
    assert_equal [true, false], [keymap.include?("cmd+t"), keymap.include?("cmd+x")]
    assert_equal({"cmd+t" => "tab.new"}, keymap.to_h)
  end

  def test_unknown_themes_fall_back_to_the_default
    assert_equal %w[tokyo-night default], [Yildun.theme("tokyo-night"), Yildun.theme("missing")].map(&:name)
  end
end
