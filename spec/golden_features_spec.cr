require "json"
require "yaml"
require "./spec_helper"

def auto_name_helper(value)
  Golden.assert_snapshot(value)
end

def json_auto_helper(value)
  Golden.assert_json_snapshot(value)
end

def yaml_auto_helper(value)
  Golden.assert_yaml_snapshot(value)
end

def binary_auto_helper(data : Bytes)
  Golden.assert_binary_snapshot(data)
end

describe Golden do
  describe ".find_spec_dir" do
    it "finds spec directory from project root" do
      spec_dir = Golden.find_spec_dir
      spec_dir = spec_dir.should_not be_nil
      spec_dir.should end_with("/spec")
    end

    it "returns nil when no spec directory found" do
      temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
      FileUtils.mkdir_p(temp_dir)
      begin
        spec_dir = Golden.find_spec_dir(temp_dir)
        spec_dir.should be_nil
      ensure
        FileUtils.rm_rf(temp_dir)
      end
    end
  end

  describe ".spec_test_data_dir" do
    it "returns spec/testdata when spec directory exists" do
      if spec_testdata = Golden.spec_test_data_dir
        spec_testdata.should end_with("/spec/testdata")
      else
        pending "spec directory not found"
      end
    end
  end

  describe ".require_equal with custom test_data_dir" do
    it "reads golden file from custom directory" do
      temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
      begin
        test_data_dir = File.join(temp_dir, "custom_testdata")
        FileUtils.mkdir_p(test_data_dir)
        golden_file = File.join(test_data_dir, "custom_test.golden")
        File.write(golden_file, "expected")

        Golden.require_equal("custom_test", "expected", test_data_dir: test_data_dir)
      ensure
        FileUtils.rm_rf(temp_dir)
      end
    end

    it "fails when golden file doesn't match" do
      temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
      begin
        test_data_dir = File.join(temp_dir, "custom_testdata")
        FileUtils.mkdir_p(test_data_dir)
        golden_file = File.join(test_data_dir, "custom_test.golden")
        File.write(golden_file, "expected")

        expect_raises(Exception, /output does not match/) do
          Golden.require_equal("custom_test", "wrong", test_data_dir: test_data_dir)
        end
      ensure
        FileUtils.rm_rf(temp_dir)
      end
    end

    it "writes golden file to custom directory when update is true" do
      temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
      begin
        test_data_dir = File.join(temp_dir, "custom_testdata")
        Golden.update = true
        Golden.require_equal("update_test", "new content", test_data_dir: test_data_dir)

        golden_file = File.join(test_data_dir, "update_test.golden")
        File.read(golden_file).should eq("new content")
      ensure
        FileUtils.rm_rf(temp_dir)
        Golden.update = false
      end
    end
  end

  describe ".with_settings" do
    it "restores original settings after block" do
      original_mode = Golden.settings.update_mode
      Golden.with_settings(update_mode: Golden::UpdateMode::Always) do
        Golden.settings.update_mode.should eq(Golden::UpdateMode::Always)
      end
      Golden.settings.update_mode.should eq(original_mode)
    end

    it "nests correctly" do
      Golden.with_settings(update_mode: Golden::UpdateMode::New) do
        Golden.with_settings(update_mode: Golden::UpdateMode::No) do
          Golden.settings.update_mode.should eq(Golden::UpdateMode::No)
        end
        Golden.settings.update_mode.should eq(Golden::UpdateMode::New)
      end
    end

    it "restores after exception" do
      original_mode = Golden.settings.update_mode
      expect_raises(Exception, "boom") do
        Golden.with_settings(update_mode: Golden::UpdateMode::New) do
          raise "boom"
        end
      end
      Golden.settings.update_mode.should eq(original_mode)
    end

    it "keeps concurrent fibers on their own settings" do
      ready = Channel(Nil).new(2)
      release_a = Channel(Nil).new
      release_b = Channel(Nil).new
      seen = Channel(String).new(2)
      outer_dir = Golden.settings.dir

      spawn do
        Golden.with_settings(dir: "dir_a") do
          ready.send(nil)
          release_a.receive
          seen.send("a=#{Golden.settings.dir}")
        end
      end

      spawn do
        Golden.with_settings(dir: "dir_b") do
          ready.send(nil)
          release_b.receive
          seen.send("b=#{Golden.settings.dir}")
        end
      end

      ready.receive
      ready.receive
      release_a.send(nil)
      a = seen.receive
      release_b.send(nil)
      b = seen.receive

      [a, b].sort.should eq(["a=dir_a", "b=dir_b"])
      Golden.settings.dir.should eq(outer_dir)
    end

    it "keeps the global settings visible to fibers without a binding" do
      outer_dir = Golden.settings.dir
      seen = Channel(String).new
      Golden.with_settings(dir: "scoped") do
        spawn { seen.send(Golden.settings.dir) }
        seen.receive.should eq(outer_dir)
      end
      Golden.settings.dir.should eq(outer_dir)
    end

    it "scopes mutators to the bound settings" do
      outer_dir = Golden.settings.dir
      outer_filters = Golden.settings.filters.size
      Golden.with_settings(dir: "scoped") do
        Golden.add_filter(/scoped/, "replacement")
        Golden.dir = "scoped"
        Golden.settings.dir.should eq("scoped")
        Golden.settings.filters.size.should eq(outer_filters + 1)
      end
      Golden.settings.dir.should eq(outer_dir)
      Golden.settings.filters.size.should eq(outer_filters)
    end
  end

  describe "UpdateMode" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    describe "Always" do
      it "writes golden file directly and passes" do
        Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
          Golden.require_equal("always_test", "content")
          golden_path = File.join(temp_dir, "always_test.golden")
          File.read(golden_path).should eq("content")
        end
      end

      it "overwrites existing golden file" do
        File.write(File.join(temp_dir, "overwrite_test.golden"), "old")
        Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
          Golden.require_equal("overwrite_test", "new")
          File.read(File.join(temp_dir, "overwrite_test.golden")).should eq("new")
        end
      end
    end

    describe "No" do
      it "passes when golden matches" do
        File.write(File.join(temp_dir, "match_test.golden"), "content")
        Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
          Golden.require_equal("match_test", "content")
        end
      end

      it "raises on mismatch" do
        File.write(File.join(temp_dir, "mismatch_test.golden"), "expected")
        Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
          expect_raises(Exception, /output does not match/) do
            Golden.require_equal("mismatch_test", "wrong")
          end
        end
      end

      it "includes the snapshot summary in mismatch errors" do
        File.write(File.join(temp_dir, "summary_test.golden"), "expected")
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
            Golden.require_equal("summary_test", "wrong", metadata_line: 12,
              source_file: "spec/summary_spec.cr", input_file: "inputs/a.txt")
          end
        end
        message = error.message || ""
        message.should contain("Snapshot file: #{temp_dir}/summary_test.golden")
        message.should contain("Snapshot: summary_test")
        message.should contain("Source: spec/summary_spec.cr:12")
        message.should contain("Input file: inputs/a.txt")
      end

      it "falls back to the metadata sidecar for the summary source" do
        File.write(File.join(temp_dir, "meta_summary.golden"), "expected")
        File.write(File.join(temp_dir, "meta_summary.golden.meta"),
          %({"name":"meta_summary","line":42,"source_file":"spec/from_meta_spec.cr"}))
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
            Golden.require_equal("meta_summary", "wrong")
          end
        end
        message = error.message || ""
        message.should contain("Source: spec/from_meta_spec.cr:42")
      end

      it "includes the expression, description, and info in the summary" do
        File.write(File.join(temp_dir, "info_summary.golden"), "expected")
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir,
            description: "users list", info: "generated from API") do
            Golden.require_equal("info_summary", "wrong", expression: "users.map(&.name)")
          end
        end
        message = error.message || ""
        message.should contain("Expression: users.map(&.name)")
        message.should contain("\nusers list\n")
        message.should contain("Info:\ngenerated from API\n")
        (message.index("Expression:") || 0).should be < (message.index("output does not match") || 0)
      end

      it "falls back to the metadata sidecar for expression, description, and info" do
        File.write(File.join(temp_dir, "meta_info.golden"), "expected")
        File.write(File.join(temp_dir, "meta_info.golden.meta"),
          %({"name":"meta_info","expression":"value","description":"from meta","info":"sidecar info"}))
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
            Golden.require_equal("meta_info", "wrong")
          end
        end
        message = error.message || ""
        message.should contain("Expression: value")
        message.should contain("\nfrom meta\n")
        message.should contain("Info:\nsidecar info\n")
      end

      it "omits the expression line when omit_expression is set" do
        File.write(File.join(temp_dir, "omit_expression.golden"), "expected")
        File.write(File.join(temp_dir, "omit_expression.golden.meta"),
          %({"name":"omit_expression","expression":"value"}))
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir,
            omit_expression: true) do
            Golden.require_equal("omit_expression", "wrong", expression: "value")
          end
        end
        message = error.message || ""
        message.should_not contain("Expression:")
      end

      it "does not create .new file on mismatch" do
        File.write(File.join(temp_dir, "no_new_test.golden"), "expected")
        Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
          expect_raises(Exception) do
            Golden.require_equal("no_new_test", "wrong")
          end
          File.exists?(File.join(temp_dir, "no_new_test.golden.new")).should be_false
        end
      end

      it "raises when golden does not exist" do
        Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
          expect_raises(Exception, /No golden file found/) do
            Golden.require_equal("nonexistent", "content")
          end
        end
      end
    end

    describe "Auto" do
      it "passes when golden matches" do
        File.write(File.join(temp_dir, "match_test.golden"), "content")
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          Golden.require_equal("match_test", "content")
        end
      end

      it "writes .snap.new and raises for new snapshot" do
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          expect_raises(Exception, /New golden file/) do
            Golden.require_equal("new_snapshot", "content")
          end
          pending_path = File.join(temp_dir, "new_snapshot.golden.new")
          File.exists?(pending_path).should be_true
          File.read(pending_path).should eq("content")
        end
      end

      it "includes the snapshot summary for new snapshots" do
        error = expect_raises(Exception, /New golden file/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
            Golden.require_equal("brand_new", "content", metadata_line: 7,
              source_file: "spec/new_spec.cr")
          end
        end
        message = error.message || ""
        message.should contain("Snapshot file: #{temp_dir}/brand_new.golden")
        message.should contain("Snapshot: brand_new")
        message.should contain("Source: spec/new_spec.cr:7")
      end

      it "includes expression, description, and info for new snapshots" do
        error = expect_raises(Exception, /New golden file/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir,
            description: "new snapshot", info: "context body") do
            Golden.require_equal("new_with_info", "content", expression: "value")
          end
        end
        message = error.message || ""
        message.should contain("Expression: value")
        message.should contain("\nnew snapshot\n")
        message.should contain("Info:\ncontext body\n")
      end

      it "writes .snap.new and raises for changed snapshot" do
        File.write(File.join(temp_dir, "changed_test.golden"), "old")
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          expect_raises(Exception, /output does not match/) do
            Golden.require_equal("changed_test", "new")
          end
          pending_path = File.join(temp_dir, "changed_test.golden.new")
          File.exists?(pending_path).should be_true
          File.read(pending_path).should eq("new")
        end
      end

      it "does not leave stale .snap.new when snapshot matches" do
        File.write(File.join(temp_dir, "clean_test.golden"), "content")
        stale = File.join(temp_dir, "clean_test.golden.new")
        File.write(stale, "stale")
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          Golden.require_equal("clean_test", "content")
        end
        File.exists?(stale).should be_false
      end
    end

    describe "New" do
      it "passes when golden matches" do
        File.write(File.join(temp_dir, "match_test.golden"), "content")
        Golden.with_settings(update_mode: Golden::UpdateMode::New, dir: temp_dir) do
          Golden.require_equal("match_test", "content")
        end
      end

      it "writes .snap.new for new snapshot" do
        Golden.with_settings(update_mode: Golden::UpdateMode::New, dir: temp_dir) do
          expect_raises(Exception, /New golden file/) do
            Golden.require_equal("new_snap", "content")
          end
          File.exists?(File.join(temp_dir, "new_snap.golden.new")).should be_true
        end
      end

      it "writes .snap.new for changed snapshot" do
        File.write(File.join(temp_dir, "changed_test.golden"), "old")
        Golden.with_settings(update_mode: Golden::UpdateMode::New, dir: temp_dir) do
          expect_raises(Exception, /output does not match/) do
            Golden.require_equal("changed_test", "new")
          end
          File.exists?(File.join(temp_dir, "changed_test.golden.new")).should be_true
        end
      end
    end

    describe "Unseen" do
      it "auto-accepts new snapshot by writing golden file" do
        Golden.with_settings(update_mode: Golden::UpdateMode::Unseen, dir: temp_dir) do
          Golden.require_equal("unseen_new", "content")
          File.read(File.join(temp_dir, "unseen_new.golden")).should eq("content")
        end
      end

      it "writes .snap.new for changed snapshot" do
        File.write(File.join(temp_dir, "unseen_changed.golden"), "old")
        Golden.with_settings(update_mode: Golden::UpdateMode::Unseen, dir: temp_dir) do
          expect_raises(Exception, /output does not match/) do
            Golden.require_equal("unseen_changed", "new")
          end
          File.exists?(File.join(temp_dir, "unseen_changed.golden.new")).should be_true
        end
      end

      it "passes when golden matches" do
        File.write(File.join(temp_dir, "unseen_match.golden"), "content")
        Golden.with_settings(update_mode: Golden::UpdateMode::Unseen, dir: temp_dir) do
          Golden.require_equal("unseen_match", "content")
        end
      end
    end
  end

  describe "assert_snapshot macro" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.group = ""
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "delegates to require_equal with explicit name" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_snapshot("explicit_name", "hello")
        File.read(File.join(temp_dir, "explicit_name.golden")).should eq("hello")
      end
    end

    it "generates name from @type when inside a method" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        auto_name_helper("macro_auto_value")
        File.read(File.join(temp_dir, "Golden/auto_name_helper.golden")).should eq("macro_auto_value")
      end
    end

    it "uses group prefix when set" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.group = "VisualTests"
        Golden.assert_snapshot("grouped_test", "grouped_value")
        File.read(File.join(temp_dir, "VisualTests/grouped_test.golden")).should eq("grouped_value")
      end
    end

    it "includes group prefix in auto-names" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.group = "VisualTests"
        auto_name_helper("grouped_auto_value")
        File.read(File.join(temp_dir, "VisualTests/Golden/auto_name_helper.golden")).should eq("grouped_auto_value")
      end
    end
  end

  describe "CI detection" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.group = ""
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "uses No-like behavior in Auto mode when CI env is set" do
      File.write(File.join(temp_dir, "ci_test.golden"), "expected")
      old_ci = ENV["CI"]?
      begin
        ENV["CI"] = "true"
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          expect_raises(Exception, /output does not match/) do
            Golden.require_equal("ci_test", "wrong")
          end
        end
      ensure
        if old_ci
          ENV["CI"] = old_ci
        else
          ENV.delete("CI")
        end
      end
    end

    it "does not create .new files in Auto mode on CI" do
      old_ci = ENV["CI"]?
      begin
        ENV["CI"] = "true"
        Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
          expect_raises(Exception) do
            Golden.require_equal("ci_new_test", "content")
          end
          File.exists?(File.join(temp_dir, "ci_new_test.golden.new")).should be_false
        end
      ensure
        if old_ci
          ENV["CI"] = old_ci
        else
          ENV.delete("CI")
        end
      end
    end
  end

  describe "filters" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.settings.filters.clear
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.settings.filters.clear
    end

    it "passes when filter makes output match golden" do
      File.write(File.join(temp_dir, "filtered_test.golden"), "hello [timestamp] world")
      output = "hello 2024-01-15 world"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_filter(/\d{4}-\d{2}-\d{2}/, "[timestamp]")
        Golden.require_equal("filtered_test", output)
      end
    end

    it "fails when filter still doesn't make output match" do
      File.write(File.join(temp_dir, "filter_fail_test.golden"), "expected")
      output = "actual"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_filter(/foo/, "bar")
        expect_raises(Exception, /output does not match/) do
          Golden.require_equal("filter_fail_test", output)
        end
      end
    end

    it "supports block-based filters" do
      File.write(File.join(temp_dir, "block_filter_test.golden"), "hello [redacted]")
      output = "hello secret123"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_filter(&.gsub(/secret\d+/, "[redacted]"))
        Golden.require_equal("block_filter_test", output)
      end
    end

    it "applies filters in order" do
      File.write(File.join(temp_dir, "multi_filter_test.golden"), "a:1 b:2")
      output = "a:1 b:2 "
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_filter(/a:\d+/, "a:1")
        Golden.add_filter(/ +$/, "")
        Golden.require_equal("multi_filter_test", output)
      end
    end

    it "filters are scoped to with_settings block" do
      File.write(File.join(temp_dir, "scoped_filter_test.golden"), "filtered")
      output = "raw"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        expect_raises(Exception, /output does not match/) do
          Golden.require_equal("scoped_filter_test", output)
        end
      end
    end
  end

  describe "custom comparator" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.settings.comparator = nil
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.settings.comparator = nil
    end

    it "uses custom comparator for comparison" do
      File.write(File.join(temp_dir, "float_test.golden"), "3.14")
      output = "3.14159"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.settings.comparator = Golden::FuzzyComparator.new(0.01)
        Golden.require_equal("float_test", output)
      end
    end

    it "custom comparator can fail" do
      File.write(File.join(temp_dir, "float_fail_test.golden"), "3.14")
      output = "3.99"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.settings.comparator = Golden::FuzzyComparator.new(0.01)
        expect_raises(Exception, /output does not match/) do
          Golden.require_equal("float_fail_test", output)
        end
      end
    end
  end

  describe "redactions" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.settings.redactions.clear
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.settings.redactions.clear
    end

    it "redacts matching patterns before comparison" do
      File.write(File.join(temp_dir, "redacted_test.golden"), "id: [redacted]")
      output = "id: abc-123-def"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_redaction(/[a-z]{3}-\d{3}-[a-z]{3}/, "[redacted]")
        Golden.require_equal("redacted_test", output)
      end
    end

    it "redactions can be combined with filters" do
      File.write(File.join(temp_dir, "combined_test.golden"), "user:[redacted] ts:[ts]")
      output = "user:john_doe ts:2024-01-15T12:00:00Z"
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.add_redaction(/[a-z]+_[a-z]+/, "[redacted]")
        Golden.add_filter(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z/, "[ts]")
        Golden.require_equal("combined_test", output)
      end
    end
  end

  describe "path_redactions" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.settings.path_redactions.clear
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.settings.path_redactions.clear
    end

    it "redacts a top-level key in JSON" do
      Golden.add_path_redaction("password", "***")
      output = %({"password":"secret","name":"test"})
      result = Golden.apply_path_redactions(output)
      result.should contain("\"password\": \"***\"")
    end

    it "redacts a nested key in JSON" do
      Golden.add_path_redaction("user.email", "***")
      output = %({"user":{"email":"a@b.com","name":"test"}})
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_json_snapshot("nested_redact", JSON.parse(output))
      end
      saved = File.read(File.join(temp_dir, "nested_redact.golden"))
      saved.should contain("\"email\": \"***\"")
    end

    it "redacts array wildcard in JSON" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.add_path_redaction("[*].id", "***")
        Golden.assert_json_snapshot("arr_redact", [{"id" => "1", "name" => "a"}, {"id" => "2", "name" => "b"}])
      end
      saved = File.read(File.join(temp_dir, "arr_redact.golden"))
      saved.scan(/"id": "(.+?)"/).size.should eq(2)
      saved.scan(/"id": "\*\*\*"/).size.should eq(2)
    end

    it "redacts an index range" do
      Golden.add_path_redaction("users[0:2].id", "***")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"users":[{"id":"1"},{"id":"2"},{"id":"3"}]}))).as_h
      users = parsed["users"].as_a
      users[0]["id"].as_s.should eq("***")
      users[1]["id"].as_s.should eq("***")
      users[2]["id"].as_s.should eq("3")
    end

    it "redacts a negative index range" do
      Golden.add_path_redaction("items[-1:].id", "***")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"items":[{"id":"1"},{"id":"2"}]}))).as_h
      items = parsed["items"].as_a
      items[0]["id"].as_s.should eq("1")
      items[1]["id"].as_s.should eq("***")
    end

    it "redacts with a wildcard segment" do
      Golden.add_path_redaction("users.*.id", "***")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"users":{"a":{"id":"1"},"b":{"id":"2"}}}))).as_h
      parsed["users"]["a"]["id"].as_s.should eq("***")
      parsed["users"]["b"]["id"].as_s.should eq("***")
    end

    it "redacts with a deep wildcard" do
      Golden.add_path_redaction("**.id", "***")
      output = %({"id":"root","user":{"id":"nested","profile":{"id":"deep"}}})
      parsed = JSON.parse(Golden.apply_path_redactions(output)).as_h
      parsed["id"].as_s.should eq("***")
      parsed["user"]["id"].as_s.should eq("***")
      parsed["user"]["profile"]["id"].as_s.should eq("***")
    end

    it "redacts a quoted key" do
      Golden.add_path_redaction(%(user["full-name"]), "***")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"user":{"full-name":"Jane"}}))).as_h
      parsed["user"]["full-name"].as_s.should eq("***")
    end

    it "passes the dotted path to dynamic redactions" do
      Golden.add_dynamic_redaction("user.email") do |_value, path|
        JSON::Any.new("<#{path}>")
      end
      parsed = JSON.parse(Golden.apply_path_redactions(%({"user":{"email":"a@b.com"}}))).as_h
      parsed["user"]["email"].as_s.should eq("<.user.email>")
    end

    it "rounds numbers at the selected path" do
      Golden.add_path_redaction("total", Golden.rounded_redaction(2))
      parsed = JSON.parse(Golden.apply_path_redactions(%({"total":1.23456,"other":1.23456}))).as_h
      parsed["total"].as_f.should eq(1.23)
      parsed["other"].as_f.should eq(1.23456)
    end

    it "sorts arrays at the selected path" do
      Golden.add_path_redaction("tags", Golden.sorted_redaction)
      parsed = JSON.parse(Golden.apply_path_redactions(%({"tags":["b","a","c"]}))).as_h
      parsed["tags"].as_a.map(&.as_s).should eq(["a", "b", "c"])
    end

    it "replaces the whole document with the identity selector" do
      Golden.add_path_redaction(".", Golden.dynamic_redaction { |_value, _path| JSON::Any.new("root") })
      Golden.apply_path_redactions(%({"a":1})).should eq(%("root"))
    end

    it "rejects malformed selectors" do
      expect_raises(ArgumentError, /invalid selector/) do
        Golden.add_path_redaction("users[0:bad]", "***")
      end
    end

    it "redacts object keys through the $key segment" do
      Golden.add_path_redaction(".hm.$key", "[key]")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"hm":{"only":42}}))).as_h
      parsed["hm"].as_h.should eq({"[key]" => JSON::Any.new(42)})
    end

    it "redacts keys under wildcard paths" do
      Golden.add_path_redaction(".users.*.$key", "[key]")
      parsed = JSON.parse(Golden.apply_path_redactions(
        %({"users":{"a":{"id":"1"},"b":{"id":"2"}}}))).as_h
      parsed["users"]["a"].as_h.keys.should eq(["[key]"])
      parsed["users"]["b"].as_h.keys.should eq(["[key]"])
    end

    it "redacts keys at every depth with a deep wildcard" do
      Golden.add_path_redaction("**.$key", "[key]")
      parsed = JSON.parse(Golden.apply_path_redactions(
        %({"root":{"nested":1}}))).as_h
      parsed.keys.should eq(["[key]"])
      parsed["[key]"].as_h.keys.should eq(["[key]"])
    end

    it "passes .$key and the original key to dynamic key redactions" do
      seen = [] of String
      Golden.add_dynamic_redaction(".hm.$key") do |value, path|
        seen << "#{value.as_s}@#{path}"
        JSON::Any.new("redacted")
      end
      parsed = JSON.parse(Golden.apply_path_redactions(%({"hm":{"a":1}}))).as_h
      parsed["hm"].as_h.keys.should eq(["redacted"])
      seen.should eq(["a@.hm.$key"])
    end

    it "applies redactions in order (value first, then key)" do
      Golden.add_path_redaction(".hm.a", "[v]")
      Golden.add_path_redaction(".hm.$key", "[k]")
      parsed = JSON.parse(Golden.apply_path_redactions(%({"hm":{"a":1}}))).as_h
      parsed["hm"].as_h.should eq({"[k]" => JSON::Any.new("[v]")})
    end

    it "stringifies non-string key replacements" do
      Golden.add_dynamic_redaction(".hm.$key") do |_value, _path|
        JSON::Any.new(0)
      end
      parsed = JSON.parse(Golden.apply_path_redactions(%({"hm":{"a":1}}))).as_h
      parsed["hm"].as_h.keys.should eq(["0"])
    end
  end

  describe "assert_json_snapshot" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.group = ""
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "serializes value as pretty JSON and compares" do
      File.write(File.join(temp_dir, "json_test.golden"), %Q({\n  "name": "test",\n  "value": 42\n}))
      output = {"name" => "test", "value" => 42}
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_json_snapshot("json_test", output)
      end
    end

    it "fails on mismatched JSON" do
      File.write(File.join(temp_dir, "json_fail_test.golden"), %Q({\n  "name": "wrong"\n}))
      output = {"name" => "test"}
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        expect_raises(Exception, /output does not match/) do
          Golden.assert_json_snapshot("json_fail_test", output)
        end
      end
    end

    it "auto-names from test context" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        json_auto_helper({"key" => "value"})
        golden_path = File.join(temp_dir, "Golden/json_auto_helper.golden")
        File.exists?(golden_path).should be_true
        File.read(golden_path).should eq(%Q({\n  "key": "value"\n}))
      end
    end

    it "handles empty hash" do
      File.write(File.join(temp_dir, "empty_json.golden"), "{}")
      output = {} of String => String
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_json_snapshot("empty_json", output)
      end
    end

    it "handles arrays" do
      File.write(File.join(temp_dir, "array_json.golden"), %Q([\n  1,\n  2,\n  3\n]))
      output = [1, 2, 3]
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_json_snapshot("array_json", output)
      end
    end

    it "uses group prefix" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.group = "API"
        Golden.assert_json_snapshot("grouped_json", {"a" => 1})
        File.exists?(File.join(temp_dir, "API/grouped_json.golden")).should be_true
      end
    end
  end

  describe "assert_yaml_snapshot" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.group = ""
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "serializes value as YAML and compares" do
      File.write(File.join(temp_dir, "yaml_test.golden"), "---\nname: test\nvalue: 42\n")
      output = {"name" => "test", "value" => 42}
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_yaml_snapshot("yaml_test", output)
      end
    end

    it "fails on mismatched YAML" do
      File.write(File.join(temp_dir, "yaml_fail_test.golden"), "---\nname: wrong\n")
      output = {"name" => "test"}
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        expect_raises(Exception, /output does not match/) do
          Golden.assert_yaml_snapshot("yaml_fail_test", output)
        end
      end
    end

    it "auto-names from test context" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        yaml_auto_helper({"key" => "value"})
        golden_path = File.join(temp_dir, "Golden/yaml_auto_helper.golden")
        File.exists?(golden_path).should be_true
        File.read(golden_path).should eq("---\nkey: value\n")
      end
    end

    it "handles nested structures" do
      File.write(File.join(temp_dir, "nested_yaml.golden"), "---\na:\n  b: 1\n  c: 2\n")
      output = {"a" => {"b" => 1, "c" => 2}}
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_yaml_snapshot("nested_yaml", output)
      end
    end

    it "handles arrays in YAML" do
      File.write(File.join(temp_dir, "array_yaml.golden"), "---\n- 1\n- 2\n- 3\n")
      output = [1, 2, 3]
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_yaml_snapshot("array_yaml", output)
      end
    end
  end

  describe "assert_binary_snapshot" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "stores binary data as base64 in golden file" do
      data = Bytes[0x00, 0x01, 0x02, 0xFF]
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_binary_snapshot("binary_test", data)
      end
      content = File.read(File.join(temp_dir, "binary_test.golden"))
      Base64.decode_string(content).should eq(String.new(data))
    end

    it "matches against existing base64 golden file" do
      data = Bytes[0xDE, 0xAD, 0xBE, 0xEF]
      encoded = Base64.encode(data)
      File.write(File.join(temp_dir, "deadbeef.golden"), encoded)
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.assert_binary_snapshot("deadbeef", data)
      end
    end

    it "raises on mismatch" do
      encoded = Base64.encode(Bytes[0x00, 0x00])
      File.write(File.join(temp_dir, "mismatch.golden"), encoded)
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        expect_raises(Exception, /output does not match/) do
          Golden.assert_binary_snapshot("mismatch", Bytes[0xFF, 0xFF])
        end
      end
    end

    it "works with auto-naming in a method context" do
      data = Bytes[0x42, 0x43]
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        binary_auto_helper(data)
        golden_path = File.join(temp_dir, "Golden/binary_auto_helper.golden")
        File.exists?(golden_path).should be_true
        Base64.decode_string(File.read(golden_path)).should eq(String.new(data))
      end
    end
  end

  describe "configure_with" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
    saved = {mode: Golden.settings.update_mode, dir: Golden.settings.dir}

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.settings.update_mode = saved[:mode]
      Golden.settings.dir = saved[:dir]
      Golden.settings.filters.clear
      Golden.settings.redactions.clear
    end

    it "sets update_mode from YAML config" do
      File.write(File.join(temp_dir, ".golden.yml"), "update_mode: \"always\"\n")
      Golden.configure_with(File.join(temp_dir, ".golden.yml"))
      Golden.settings.update_mode.should eq(Golden::UpdateMode::Always)
    end

    it "sets dir from YAML config" do
      File.write(File.join(temp_dir, ".golden.yml"), "dir: \"my_snapshots\"\n")
      Golden.configure_with(File.join(temp_dir, ".golden.yml"))
      Golden.settings.dir.should eq("my_snapshots")
    end

    it "adds filters from YAML config" do
      File.write(File.join(temp_dir, ".golden.yml"), <<-YAML
        filters:
          - pattern: "\\\\d+"
            replacement: "[NUM]"
        YAML
      )
      Golden.configure_with(File.join(temp_dir, ".golden.yml"))
      Golden.settings.filters.size.should eq(1)
    end

    it "adds redactions from YAML config" do
      File.write(File.join(temp_dir, ".golden.yml"), <<-YAML
        redactions:
          - pattern: "token=\\\\w+"
            replacement: "[TOKEN]"
        YAML
      )
      Golden.configure_with(File.join(temp_dir, ".golden.yml"))
      Golden.settings.redactions.size.should eq(1)
    end

    it "raises on missing config file" do
      expect_raises(Exception, /Config file not found/) do
        Golden.configure_with(File.join(temp_dir, "nonexistent.yml"))
      end
    end
  end

  describe "auto_configure!" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
    saved_mode = Golden.settings.update_mode

    after_each do
      Golden.settings.update_mode = saved_mode
    end

    it "finds and loads .golden.yml from project root" do
      FileUtils.mkdir_p(temp_dir)
      File.write(File.join(temp_dir, "shard.yml"), "name: test\n")
      File.write(File.join(temp_dir, ".golden.yml"), "update_mode: \"no\"\n")
      Golden.settings.update_mode = Golden::UpdateMode::Auto # reset
      Golden.auto_configure!(temp_dir)
      Golden.settings.update_mode.should eq(Golden::UpdateMode::No)
    end

    it "does nothing when no .golden.yml exists" do
      FileUtils.mkdir_p(temp_dir)
      Golden.auto_configure!(temp_dir)
      # should not raise
    end
  end

  describe "snapshot_metadata" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "stores metadata when creating a snapshot" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_snapshot("meta_test", "content")
      end
      meta = Golden.snapshot_metadata("meta_test", temp_dir)
      meta.should_not be_nil
      if m = meta
        m["name"].should eq("meta_test")
        m["line"].should_not be_nil
      end
    end

    it "includes creation timestamp" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_snapshot("timestamp_test", "data")
      end
      meta = Golden.snapshot_metadata("timestamp_test", temp_dir)
      meta.should_not be_nil
      if m = meta
        m["created_at"].to_s.should_not be_empty
      end
    end

    it "returns nil for snapshots without metadata" do
      File.write(File.join(temp_dir, "legacy.golden"), "old")
      Golden.snapshot_metadata("legacy", temp_dir).should be_nil
    end

    it "stores metadata for json snapshots" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_json_snapshot("json_meta", {"key" => "val"})
      end
      meta = Golden.snapshot_metadata("json_meta", temp_dir)
      meta.should_not be_nil
      if m = meta
        m["name"].should eq("json_meta")
      end
    end

    it "stores metadata for yaml snapshots" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_yaml_snapshot("yaml_meta", {"a" => 1})
      end
      meta = Golden.snapshot_metadata("yaml_meta", temp_dir)
      meta.should_not be_nil
      if m = meta
        m["name"].should eq("yaml_meta")
      end
    end

    it "stores metadata for binary snapshots" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_binary_snapshot("bin_meta", Bytes[0x01, 0x02])
      end
      meta = Golden.snapshot_metadata("bin_meta", temp_dir)
      meta.should_not be_nil
      if m = meta
        m["name"].should eq("bin_meta")
      end
    end

    it "defaults to golden dir when no dir given" do
      old_dir = Golden.dir
      begin
        Golden.dir = temp_dir
        Golden.with_settings(update_mode: Golden::UpdateMode::Always) do
          Golden.assert_snapshot("default_dir_meta", "x")
        end
        Golden.snapshot_metadata("default_dir_meta").should_not be_nil
      ensure
        Golden.dir = old_dir
      end
    end

    it "writes metadata for accept_all!" do
      File.write(File.join(temp_dir, "promoted.golden.new"), "data")
      Golden.accept_all!(temp_dir)
      meta = Golden.snapshot_metadata("promoted", temp_dir)
      meta.should_not be_nil
    end
  end

  describe "force_pass" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      ENV["GOLDEN_FORCE_PASS"] = "1"
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      ENV.delete("GOLDEN_FORCE_PASS")
    end

    it "does not raise on new snapshot when GOLDEN_FORCE_PASS is set" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
        Golden.assert_snapshot("new_snap", "content")
      end
      File.exists?(File.join(temp_dir, "new_snap.golden.new")).should be_true
    end

    it "does not raise on mismatch when GOLDEN_FORCE_PASS is set" do
      File.write(File.join(temp_dir, "mismatch.golden"), "old")
      Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
        Golden.assert_snapshot("mismatch", "new")
      end
      File.exists?(File.join(temp_dir, "mismatch.golden.new")).should be_true
    end

    it "still raises on new snapshot when GOLDEN_FORCE_PASS is not set" do
      ENV.delete("GOLDEN_FORCE_PASS")
      Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
        expect_raises(Exception, /New golden file/) do
          Golden.assert_snapshot("no_env", "output")
        end
      end
    end

    it "still raises on mismatch when GOLDEN_FORCE_PASS is not set" do
      File.write(File.join(temp_dir, "mismatch.golden"), "expected")
      ENV.delete("GOLDEN_FORCE_PASS")
      Golden.with_settings(update_mode: Golden::UpdateMode::Auto, dir: temp_dir) do
        expect_raises(Exception, /output does not match/) do
          Golden.assert_snapshot("mismatch", "actual")
        end
      end
    end
  end

  describe "status" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "reports snapshot counts" do
      File.write(File.join(temp_dir, "a.golden"), "a")
      File.write(File.join(temp_dir, "b.golden.new"), "b")
      File.write(File.join(temp_dir, "c.golden"), "c")
      File.write(File.join(temp_dir, "c.golden.meta"), "{}")
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("a", "a")
        Golden.assert_snapshot("c", "c")
      end
      s = Golden.status(temp_dir)
      s["snapshots"].should eq(2)
      s["pending"].should eq(1)
      s["metadata"].should eq(1)
      s["orphans"].should eq(0)
    end

    it "reports orphans" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      Golden.reset_tracking!
      s = Golden.status(temp_dir)
      s["orphans"].should eq(1)
    end

    it "reports zero counts for empty dir" do
      s = Golden.status(temp_dir)
      s["snapshots"].should eq(0)
      s["pending"].should eq(0)
    end

    it "defaults to Golden.dir" do
      old_dir = Golden.dir
      begin
        Golden.dir = temp_dir
        File.write(File.join(temp_dir, "x.golden"), "x")
        s = Golden.status
        s["snapshots"].should eq(1)
      ensure
        Golden.dir = old_dir
      end
    end
  end

  describe "serializer_registry" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "registers and uses a custom serializer" do
      Golden.register_serializer(:upcase, ->(v : String) { v.upcase })
      result = Golden.serialize("hello", :upcase)
      result.should eq("HELLO")
    end

    it "uses serializer from settings" do
      Golden.register_serializer(:reverse, ->(v : String) { v.reverse })
      Golden.with_settings(serializer: :reverse, update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.require_equal("by_serializer", "hello")
      end
      File.read(File.join(temp_dir, "by_serializer.golden")).should eq("olleh")
    end

    it "raises on unknown serializer" do
      expect_raises(Exception, /Unknown serializer/) do
        Golden.serialize("x", :nonexistent)
      end
    end
  end

  describe "glob_snapshots" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
    input_dir = File.join(temp_dir, "inputs")

    before_each do
      FileUtils.mkdir_p(input_dir)
      Golden.group = ""
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "creates golden files from glob matches in Always mode" do
      File.write(File.join(input_dir, "hello.txt"), "hello world")
      File.write(File.join(input_dir, "goodbye.txt"), "goodbye world")
      Golden.update = true
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      Golden.update = false
      File.read(File.join(temp_dir, "hello.golden")).should eq("hello world")
      File.read(File.join(temp_dir, "goodbye.golden")).should eq("goodbye world")
    end

    it "compares existing golden files against glob matches" do
      File.write(File.join(input_dir, "match.txt"), "content")
      File.write(File.join(temp_dir, "match.golden"), "content")
      Golden.update = false
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
    end

    it "raises on mismatch" do
      File.write(File.join(input_dir, "mismatch.txt"), "actual")
      File.write(File.join(temp_dir, "mismatch.golden"), "expected")
      Golden.update = false
      expect_raises(Exception, /output does not match/) do
        Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      end
    end

    it "processes files in sorted order" do
      File.write(File.join(input_dir, "a_first.txt"), "a")
      File.write(File.join(input_dir, "b_second.txt"), "b")
      Golden.update = true
      names = [] of String
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) do |path|
        names << File.basename(path)
        File.read(path)
      end
      Golden.update = false
      names.should eq(["a_first.txt", "b_second.txt"])
    end

    it "works with block transforming content" do
      File.write(File.join(input_dir, "transform.txt"), "raw")
      Golden.update = true
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) do |path|
        File.read(path).upcase
      end
      Golden.update = false
      File.read(File.join(temp_dir, "transform.golden")).should eq("RAW")
    end

    it "uses snapshot group prefix" do
      File.write(File.join(input_dir, "grouped.txt"), "content")
      Golden.update = true
      Golden.group = "GlobTests"
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      Golden.update = false
      File.read(File.join(temp_dir, "GlobTests/grouped.golden")).should eq("content")
    end

    it "yields the matched path to the block" do
      File.write(File.join(input_dir, "path_check.txt"), "data")
      seen_paths = [] of String
      Golden.update = true
      Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) do |path|
        seen_paths << path
        File.read(path)
      end
      Golden.update = false
      seen_paths.size.should eq(1)
      seen_paths.first.should contain("path_check.txt")
    end
  end

  describe "pending_snapshots" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "returns empty array when no pending snapshots exist" do
      results = Golden.pending_snapshots(temp_dir)
      results.should be_a(Array(String))
      results.should be_empty
    end

    it "finds .snap.new files in the directory" do
      File.write(File.join(temp_dir, "test1.golden.new"), "pending1")
      File.write(File.join(temp_dir, "test2.golden.new"), "pending2")
      results = Golden.pending_snapshots(temp_dir)
      results.size.should eq(2)
      results.should contain(File.join(temp_dir, "test1.golden.new"))
      results.should contain(File.join(temp_dir, "test2.golden.new"))
    end

    it "ignores .golden files without .new suffix" do
      File.write(File.join(temp_dir, "accepted.golden"), "accepted")
      File.write(File.join(temp_dir, "pending.golden.new"), "pending")
      results = Golden.pending_snapshots(temp_dir)
      results.size.should eq(1)
      results.first.should contain("pending.golden.new")
    end

    it "finds pending snapshots in subdirectories" do
      sub_dir = File.join(temp_dir, "nested")
      FileUtils.mkdir_p(sub_dir)
      File.write(File.join(sub_dir, "deep.golden.new"), "deep_pending")
      results = Golden.pending_snapshots(temp_dir)
      results.size.should eq(1)
      results.first.should contain("nested/deep.golden.new")
    end

    it "defaults to Golden.dir when no argument given" do
      old_dir = Golden.dir
      begin
        Golden.dir = temp_dir
        File.write(File.join(temp_dir, "default.golden.new"), "default_pending")
        results = Golden.pending_snapshots
        results.should contain(File.join(temp_dir, "default.golden.new"))
      ensure
        Golden.dir = old_dir
      end
    end
  end

  describe "pending directory" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
    pending_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      FileUtils.mkdir_p(pending_dir)
      ENV["GOLDEN_PENDING_DIR"] = pending_dir
    end

    after_each do
      ENV.delete("GOLDEN_PENDING_DIR")
      ENV.delete("INSTA_PENDING_DIR")
      FileUtils.rm_rf(temp_dir)
      FileUtils.rm_rf(pending_dir)
      Golden.reset_tracking!
    end

    it "reads GOLDEN_PENDING_DIR and falls back to INSTA_PENDING_DIR" do
      Golden.pending_dir.should eq(pending_dir)
      ENV.delete("GOLDEN_PENDING_DIR")
      ENV["INSTA_PENDING_DIR"] = pending_dir
      Golden.pending_dir.should eq(pending_dir)
      ENV["INSTA_PENDING_DIR"] = "  "
      Golden.pending_dir.should be_nil
    end

    it "mirrors the snapshot path under the pending directory" do
      golden_path = File.join(temp_dir, "Nested", "snap.golden")
      Golden.pending_snapshot_path(golden_path, temp_dir)
        .should eq(File.join(pending_dir, "Nested", "snap.golden.new"))
    end

    it "maps a pending path back to its golden path" do
      pending_path = File.join(pending_dir, "Nested", "snap.golden.new")
      Golden.golden_path_for_pending(pending_path, temp_dir)
        .should eq(File.join(temp_dir, "Nested", "snap.golden"))
    end

    it "refuses paths that would escape the pending directory" do
      golden_path = File.join(temp_dir, "..", "escape.golden")
      expect_raises(Exception, /escape the pending directory/) do
        Golden.pending_snapshot_path(golden_path, temp_dir)
      end
    end

    it "writes pending snapshots to the pending directory on mismatch" do
      golden_path = File.join(temp_dir, "direct.golden")
      File.write(golden_path, "old")

      expect_raises(Exception, /output does not match/) do
        Golden.with_settings(dir: temp_dir, update_mode: Golden::UpdateMode::New) do
          Golden.require_equal("direct", "new")
        end
      end

      pending_path = File.join(pending_dir, "direct.golden.new")
      File.exists?(pending_path).should be_true
      File.exists?(File.join(temp_dir, "direct.golden.new")).should be_false
      Golden.pending_snapshots(temp_dir).should eq([pending_path])
    end

    it "promotes pending snapshots back to the snapshot directory" do
      File.write(File.join(temp_dir, "direct.golden"), "old")
      pending_path = File.join(pending_dir, "direct.golden.new")
      File.write(pending_path, "new")

      Golden.accept_all!(temp_dir).should eq([File.join(temp_dir, "direct.golden")])
      File.read(File.join(temp_dir, "direct.golden")).should eq("new")
      File.exists?(pending_path).should be_false
      File.exists?(File.join(pending_dir, "direct.golden")).should be_false
    end

    it "rejects pending snapshots in the pending directory" do
      pending_path = File.join(pending_dir, "direct.golden.new")
      File.write(pending_path, "new")

      Golden.reject_all!(temp_dir).should eq([pending_path])
      File.exists?(pending_path).should be_false
    end

    it "counts pending snapshots in status" do
      File.write(File.join(pending_dir, "direct.golden.new"), "new")
      Golden.status(temp_dir)["pending"].should eq(1)
    end
  end

  describe "unreferenced_snapshots" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "returns empty when every golden file has been accessed" do
      File.write(File.join(temp_dir, "used.golden"), "used")
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("used", "used")
        results = Golden.unreferenced_snapshots
        results.should be_empty
      end
    end

    it "reports golden files that were not accessed" do
      File.write(File.join(temp_dir, "used.golden"), "used")
      File.write(File.join(temp_dir, "orphan.golden"), "orphan")
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("used", "used")
        results = Golden.unreferenced_snapshots
        results.size.should eq(1)
        results.first.should contain("orphan.golden")
      end
    end

    it "handles multiple unreferenced snapshots" do
      File.write(File.join(temp_dir, "a.golden"), "a")
      File.write(File.join(temp_dir, "b.golden"), "b")
      File.write(File.join(temp_dir, "c.golden"), "c")
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("a", "a")
        results = Golden.unreferenced_snapshots
        results.size.should eq(2)
      end
    end

    it "ignores non-golden files" do
      File.write(File.join(temp_dir, "readme.md"), "docs")
      Golden.reset_tracking!
      results = Golden.unreferenced_snapshots(temp_dir)
      results.should be_empty
    end
  end

  describe "unreferenced snapshot policy" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))
    refs_file = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.reset_tracking!
    end

    after_each do
      ENV.delete("GOLDEN_SNAPSHOT_REFERENCES_FILE")
      ENV.delete("GOLDEN_UNREFERENCED")
      Golden.unreferenced = Golden::UnreferencedMode::Ignore
      FileUtils.rm_rf(temp_dir)
      File.delete(refs_file) if File.exists?(refs_file)
      Golden.reset_tracking!
    end

    it "parses mode spellings and rejects unknown values" do
      Golden::UnreferencedMode.parse("auto").should eq(Golden::UnreferencedMode::Auto)
      Golden::UnreferencedMode.parse("reject").should eq(Golden::UnreferencedMode::Reject)
      Golden::UnreferencedMode.parse("error").should eq(Golden::UnreferencedMode::Reject)
      Golden::UnreferencedMode.parse("delete").should eq(Golden::UnreferencedMode::Delete)
      Golden::UnreferencedMode.parse("warn").should eq(Golden::UnreferencedMode::Warn)
      Golden::UnreferencedMode.parse("ignore").should eq(Golden::UnreferencedMode::Ignore)
      Golden::UnreferencedMode.parse(" DELETE ").should eq(Golden::UnreferencedMode::Delete)
      Golden::UnreferencedMode.parse("bogus").should be_nil
    end

    it "resolves auto to reject in CI and delete locally" do
      auto = Golden::UnreferencedMode::Auto
      auto.resolve(true).should eq(Golden::UnreferencedMode::Reject)
      auto.resolve(false).should eq(Golden::UnreferencedMode::Delete)
      Golden::UnreferencedMode::Warn.resolve(true).should eq(Golden::UnreferencedMode::Warn)
    end

    it "does nothing under ignore" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      Golden.handle_unreferenced_snapshots!(temp_dir, Golden::UnreferencedMode::Ignore).should be_empty
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_true
    end

    it "keeps files under warn" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      files = Golden.handle_unreferenced_snapshots!(temp_dir, Golden::UnreferencedMode::Warn)
      files.size.should eq(1)
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_true
    end

    it "deletes files and metadata under delete" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      File.write(File.join(temp_dir, "orphan.golden.meta"), "{}")
      files = Golden.handle_unreferenced_snapshots!(temp_dir, Golden::UnreferencedMode::Delete)
      files.size.should eq(1)
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_false
      File.exists?(File.join(temp_dir, "orphan.golden.meta")).should be_false
    end

    it "raises under reject and keeps the files" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      expect_raises(Golden::UnreferencedSnapshotsError, /unreferenced snapshots/) do
        Golden.handle_unreferenced_snapshots!(temp_dir, Golden::UnreferencedMode::Reject)
      end
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_true
    end

    it "uses the configured policy when no mode is passed" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      Golden.unreferenced = Golden::UnreferencedMode::Delete
      Golden.handle_unreferenced_snapshots!(temp_dir).size.should eq(1)
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_false
    end

    it "memoizes referenced snapshot paths to the references file" do
      ENV["GOLDEN_SNAPSHOT_REFERENCES_FILE"] = refs_file
      File.write(File.join(temp_dir, "used.golden"), "used")
      File.write(File.join(temp_dir, "orphan.golden"), "orphan")

      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("used", "used")
      end

      File.read(refs_file).should contain("used.golden")

      # Clear in-process tracking to prove the file alone marks it referenced.
      Golden.reset_tracking!
      Golden.unreferenced_snapshots(temp_dir).map { |path| File.basename(path) }.should eq(["orphan.golden"])
    end

    it "removes the references file after handling" do
      ENV["GOLDEN_SNAPSHOT_REFERENCES_FILE"] = refs_file
      File.write(refs_file, "/tmp/used.golden\n")
      File.write(File.join(temp_dir, "orphan.golden"), "x")

      Golden.handle_unreferenced_snapshots!(temp_dir, Golden::UnreferencedMode::Warn)
      File.exists?(refs_file).should be_false
    end

    it "is a no-op without a references file" do
      Golden.snapshot_references_file.should be_nil
      Golden.memoize_snapshot_file(File.join(temp_dir, "x.golden"))
      File.exists?(refs_file).should be_false
    end

    it "reads the policy from GOLDEN_UNREFERENCED in init" do
      ENV["GOLDEN_UNREFERENCED"] = "warn"
      Golden.init
      Golden.unreferenced.should eq(Golden::UnreferencedMode::Warn)

      ENV["GOLDEN_UNREFERENCED"] = "bogus"
      expect_raises(Exception, /invalid unreferenced mode/) do
        Golden.init
      end
    end

    it "reads the policy from the config file" do
      config = File.join(temp_dir, ".golden.yml")
      File.write(config, "unreferenced: delete\n")
      Golden.configure_with(config)
      Golden.unreferenced.should eq(Golden::UnreferencedMode::Delete)

      File.write(config, "unreferenced: bogus\n")
      expect_raises(Exception, /invalid unreferenced mode/) do
        Golden.configure_with(config)
      end
    end
  end

  describe "cleanup!" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "removes unreferenced golden files" do
      File.write(File.join(temp_dir, "used.golden"), "used")
      File.write(File.join(temp_dir, "orphan.golden"), "orphan")
      Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
        Golden.reset_tracking!
        Golden.assert_snapshot("used", "used")
        removed = Golden.cleanup!
        removed.size.should eq(1)
        removed.first.should contain("orphan.golden")
        File.exists?(File.join(temp_dir, "orphan.golden")).should be_false
        File.exists?(File.join(temp_dir, "used.golden")).should be_true
      end
    end

    it "also removes orphan metadata files" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      File.write(File.join(temp_dir, "orphan.golden.meta"), "{}")
      Golden.reset_tracking!
      Golden.cleanup!(temp_dir)
      File.exists?(File.join(temp_dir, "orphan.golden.meta")).should be_false
    end

    it "dry-run returns files but does not delete" do
      File.write(File.join(temp_dir, "orphan.golden"), "x")
      Golden.reset_tracking!
      removed = Golden.cleanup!(temp_dir, dry_run: true)
      removed.size.should eq(1)
      File.exists?(File.join(temp_dir, "orphan.golden")).should be_true
    end

    it "defaults to Golden.dir" do
      old_dir = Golden.dir
      begin
        Golden.dir = temp_dir
        File.write(File.join(temp_dir, "orphan.golden"), "x")
        Golden.reset_tracking!
        Golden.cleanup!.size.should eq(1)
      ensure
        Golden.dir = old_dir
      end
    end
  end

  describe "accept_all!" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "promotes .golden.new to .golden" do
      File.write(File.join(temp_dir, "test.golden.new"), "content")
      accepted = Golden.accept_all!(temp_dir)
      accepted.size.should eq(1)
      accepted.first.should contain("test.golden")
      File.read(File.join(temp_dir, "test.golden")).should eq("content")
      File.exists?(File.join(temp_dir, "test.golden.new")).should be_false
    end

    it "returns empty array when no pending snapshots exist" do
      accepted = Golden.accept_all!(temp_dir)
      accepted.should be_empty
    end

    it "promotes multiple pending snapshots" do
      File.write(File.join(temp_dir, "a.golden.new"), "a")
      File.write(File.join(temp_dir, "b.golden.new"), "b")
      accepted = Golden.accept_all!(temp_dir)
      accepted.size.should eq(2)
      File.read(File.join(temp_dir, "a.golden")).should eq("a")
      File.read(File.join(temp_dir, "b.golden")).should eq("b")
    end

    it "promotes pending snapshots in subdirectories" do
      sub = File.join(temp_dir, "sub")
      FileUtils.mkdir_p(sub)
      File.write(File.join(sub, "deep.golden.new"), "deep")
      accepted = Golden.accept_all!(temp_dir)
      accepted.size.should eq(1)
      accepted.first.should contain("sub/deep.golden")
      File.read(File.join(sub, "deep.golden")).should eq("deep")
    end

    it "overwrites existing .golden files" do
      File.write(File.join(temp_dir, "existing.golden"), "old")
      File.write(File.join(temp_dir, "existing.golden.new"), "new")
      Golden.accept_all!(temp_dir)
      File.read(File.join(temp_dir, "existing.golden")).should eq("new")
    end

    it "defaults to golden dir" do
      old_dir = Golden.dir
      begin
        Golden.dir = temp_dir
        File.write(File.join(temp_dir, "test.golden.new"), "auto")
        accepted = Golden.accept_all!
        accepted.size.should eq(1)
      ensure
        Golden.dir = old_dir
      end
    end
  end

  describe "reject_all!" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "removes .golden.new files" do
      File.write(File.join(temp_dir, "test.golden.new"), "pending")
      rejected = Golden.reject_all!(temp_dir)
      rejected.size.should eq(1)
      rejected.first.should contain("test.golden.new")
      File.exists?(File.join(temp_dir, "test.golden.new")).should be_false
    end

    it "does not affect .golden files" do
      File.write(File.join(temp_dir, "kept.golden"), "accepted")
      File.write(File.join(temp_dir, "removed.golden.new"), "pending")
      Golden.reject_all!(temp_dir)
      File.read(File.join(temp_dir, "kept.golden")).should eq("accepted")
    end

    it "returns empty when no pending files exist" do
      Golden.reject_all!(temp_dir).should be_empty
    end
  end

  describe "snapshot metadata capture" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "records description, info, input_file, expression, source_file, and line" do
      Golden.with_settings(
        update_mode: Golden::UpdateMode::Always,
        dir: temp_dir,
        description: "users list",
        info: "generated in spec",
        input_file: "spec/fixtures/users.txt"
      ) do
        Golden.require_equal("metadata/full", "value",
          metadata_line: 42,
          expression: "users.map(&.name)",
          source_file: File.expand_path(__FILE__))
      end

      if meta = Golden.snapshot_metadata("metadata/full", temp_dir)
        meta["expression"].as_s.should eq("users.map(&.name)")
        meta["description"].as_s.should eq("users list")
        meta["info"].as_s.should eq("generated in spec")
        meta["input_file"].as_s.should eq("spec/fixtures/users.txt")
        meta["line"].as_i.should eq(42)
        meta["source_file"].as_s.should end_with("spec/golden_features_spec.cr")
        meta["source_file"].as_s.starts_with?("/").should be_false
      else
        fail "metadata sidecar was not written"
      end
    end

    it "omits the expression when omit_expression is enabled" do
      Golden.with_settings(
        update_mode: Golden::UpdateMode::Always,
        dir: temp_dir,
        omit_expression: true
      ) do
        Golden.require_equal("metadata/omit", "value", expression: "value")
      end

      if meta = Golden.snapshot_metadata("metadata/omit", temp_dir)
        meta.has_key?("expression").should be_false
      else
        fail "metadata sidecar was not written"
      end
    end

    it "captures the expression from the assertion macro" do
      value = "macro value"
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_snapshot("metadata/macro", value)
      end

      if meta = Golden.snapshot_metadata("metadata/macro", temp_dir)
        meta["expression"].as_s.should eq("value")
      else
        fail "metadata sidecar was not written"
      end
    end

    it "carries pending metadata through accept_all!" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Unseen, dir: temp_dir) do
        Golden.require_equal("metadata/pending", "first", metadata_line: 7, expression: "first")
        expect_raises(Exception, /output does not match/) do
          Golden.require_equal("metadata/pending", "second", metadata_line: 7, expression: "second")
        end
      end

      File.exists?(File.join(temp_dir, "metadata/pending.golden.new.meta")).should be_true
      Golden.accept_all!(temp_dir)

      if meta = Golden.snapshot_metadata("metadata/pending", temp_dir)
        meta["expression"].as_s.should eq("second")
        meta["line"].as_i.should eq(7)
      else
        fail "pending metadata was not promoted"
      end
    end

    it "records the input file for glob snapshots" do
      input_dir = File.join(temp_dir, "inputs")
      FileUtils.mkdir_p(input_dir)
      File.write(File.join(input_dir, "a.txt"), "data_a")

      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.glob_snapshots(File.join(input_dir, "*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      end

      if meta = Golden.snapshot_metadata("a", temp_dir)
        meta["input_file"].as_s.should eq(File.join(input_dir, "a.txt"))
      else
        fail "metadata sidecar was not written"
      end
    end
  end

  describe "snapshot naming" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "appends snapshot_suffix to the file name" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir, snapshot_suffix: "unit") do
        Golden.require_equal("naming/suffix", "value")
      end

      File.exists?(File.join(temp_dir, "naming/suffix@unit.golden")).should be_true
    end

    it "applies the suffix to macro names" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir, snapshot_suffix: "unit") do
        Golden.assert_snapshot("naming/macro", "value")
      end

      File.exists?(File.join(temp_dir, "naming/macro@unit.golden")).should be_true
    end

    it "prepends the module name when enabled" do
      Golden.with_settings(
        update_mode: Golden::UpdateMode::Always,
        dir: temp_dir,
        prepend_module_to_snapshot: true
      ) do
        Golden.require_equal("naming/named", "value", module_name: "MyClass")
      end

      File.exists?(File.join(temp_dir, "MyClass/naming/named.golden")).should be_true
    end

    it "does not prepend the module name by default" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.require_equal("naming/plain", "value", module_name: "MyClass")
      end

      File.exists?(File.join(temp_dir, "naming/plain.golden")).should be_true
    end

    it "composes suffix and module prefix" do
      Golden.with_settings(
        update_mode: Golden::UpdateMode::Always,
        dir: temp_dir,
        snapshot_suffix: "v2",
        prepend_module_to_snapshot: true
      ) do
        Golden.require_equal("naming/both", "value", module_name: "Feature")
      end

      File.exists?(File.join(temp_dir, "Feature/naming/both@v2.golden")).should be_true
    end

    it "allows identical repeated assertions inside allow_duplicates" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.allow_duplicates do
          Golden.require_equal("naming/dup", "same")
          Golden.require_equal("naming/dup", "same")
        end
      end

      Golden.allow_duplicates?.should be_false
      File.read(File.join(temp_dir, "naming/dup.golden")).should eq("same")
    end

    it "raises when repeated assertions differ inside allow_duplicates" do
      expect_raises(Exception, /does not match the previous snapshot/) do
        Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
          Golden.allow_duplicates do
            Golden.require_equal("naming/dup", "first")
            Golden.require_equal("naming/dup", "second")
          end
        end
      end
    end
  end

  describe "output normalization settings" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "strips ANSI escape codes when enabled" do
      Golden.with_settings(
        update_mode: Golden::UpdateMode::Always,
        dir: temp_dir,
        strip_ansi_escape_codes: true
      ) do
        Golden.require_equal("ansi/strip", "\e[31mred\e[0m text")
      end

      File.read(File.join(temp_dir, "ansi/strip.golden")).should eq("red text")
    end

    it "keeps ANSI escape codes by default" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.require_equal("ansi/keep", "\e[31mred\e[0m")
      end

      File.read(File.join(temp_dir, "ansi/keep.golden")).should eq("\e[31mred\e[0m")
    end

    it "sorts JSON map keys when sort_maps is enabled" do
      value = {"b" => 2, "a" => {"d" => 4, "c" => 3}}
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir, sort_maps: true) do
        Golden.assert_json_snapshot("json/sorted", value)
      end

      parsed = JSON.parse(File.read(File.join(temp_dir, "json/sorted.golden"))).as_h
      parsed.keys.should eq(["a", "b"])
      parsed["a"].as_h.keys.should eq(["c", "d"])
    end

    it "sorts only the maps selected by sort_selector" do
      value = {"a" => {"y" => 1, "x" => 2}, "b" => {"d" => 4, "c" => 3}}
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir, sort_selector: ".b") do
        Golden.assert_json_snapshot("json/selector", value)
      end

      parsed = JSON.parse(File.read(File.join(temp_dir, "json/selector.golden"))).as_h
      parsed["a"].as_h.keys.should eq(["y", "x"])
      parsed["b"].as_h.keys.should eq(["c", "d"])
    end

    it "preserves JSON key order by default" do
      value = {"b" => 2, "a" => 1}
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
        Golden.assert_json_snapshot("json/unsorted", value)
      end

      JSON.parse(File.read(File.join(temp_dir, "json/unsorted.golden"))).as_h.keys.should eq(["b", "a"])
    end

    it "raises when a glob matches nothing" do
      expect_raises(Exception, /did not match any files/) do
        Golden.glob_snapshots(File.join(temp_dir, "nothing-*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      end
    end

    it "allows empty globs when enabled" do
      Golden.with_settings(allow_empty_glob: true) do
        Golden.glob_snapshots(File.join(temp_dir, "nothing-*.txt"), test_data_dir: temp_dir) { |path| File.read(path) }
      end
    end

    it "returns true when the external diff tool succeeds" do
      Golden.invoke_external_diff_tool("true", "old", "new", File.join(temp_dir, "x.golden")).should be_true
    end

    it "returns false when the external diff tool fails" do
      Golden.invoke_external_diff_tool("false", "old", "new").should be_false
    end

    it "uses GOLDEN_DIFF_TOOL instead of the built-in diff on mismatch" do
      previous = ENV["GOLDEN_DIFF_TOOL"]?
      File.write(File.join(temp_dir, "extdiff.golden"), "expected")
      begin
        ENV["GOLDEN_DIFF_TOOL"] = "true"
        error = expect_raises(Exception, /output does not match/) do
          Golden.with_settings(update_mode: Golden::UpdateMode::No, dir: temp_dir) do
            Golden.require_equal("extdiff", "actual")
          end
        end
        if message = error.message
          message.should_not contain("diff:")
        end
      ensure
        if previous
          ENV["GOLDEN_DIFF_TOOL"] = previous
        else
          ENV.delete("GOLDEN_DIFF_TOOL")
        end
      end
    end
  end

  describe "settings controls" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
    end

    it "clears filters and redactions" do
      old_filters = Golden.settings.filters.dup
      old_redactions = Golden.settings.redactions.dup
      begin
        Golden.add_filter(/hello/, "goodbye")
        Golden.add_redaction(/token=\w+/, "token=X")
        Golden.clear_filters
        Golden.clear_redactions

        Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir) do
          Golden.require_equal("settings/cleared", "hello token=abc")
        end

        File.read(File.join(temp_dir, "settings/cleared.golden")).should eq("hello token=abc")
      ensure
        Golden.settings.filters = old_filters
        Golden.settings.redactions = old_redactions
      end
    end

    it "removes metadata settings" do
      Golden.with_settings(
        description: "d",
        info: "i",
        input_file: "f",
        snapshot_suffix: "s"
      ) do
        Golden.settings.has_info?.should be_true

        Golden.remove_description
        Golden.remove_info
        Golden.remove_input_file
        Golden.remove_snapshot_suffix

        Golden.settings.description.should be_nil
        Golden.settings.info.should be_nil
        Golden.settings.input_file.should be_nil
        Golden.settings.snapshot_suffix.should eq("")
        Golden.settings.has_info?.should be_false
      end
    end

    it "writes unsuffixed names after remove_snapshot_suffix" do
      Golden.with_settings(update_mode: Golden::UpdateMode::Always, dir: temp_dir, snapshot_suffix: "unit") do
        Golden.remove_snapshot_suffix
        Golden.require_equal("settings/removed_suffix", "value")
      end

      File.exists?(File.join(temp_dir, "settings/removed_suffix.golden")).should be_true
    end
  end

  describe "inline snapshots" do
    temp_dir = File.join(Dir.tempdir, Random::Secure.hex(8))

    before_each do
      FileUtils.mkdir_p(temp_dir)
      Golden.reset_tracking!
    end

    after_each do
      FileUtils.rm_rf(temp_dir)
      Golden.reset_tracking!
    end

    it "passes when the value matches the inline literal" do
      Golden.with_settings(dir: temp_dir) do
        Golden.assert_inline("hello", "hello", file: "spec/example_spec.cr", line: 3)
      end
      Golden.pending_inline_snapshots(temp_dir).should be_empty
    end

    it "normalizes common indentation and blank lines" do
      Golden.normalize_inline("\n    a\n      b\n\n").should eq("a\n  b")
    end

    it "records a pending inline snapshot on mismatch" do
      error = expect_raises(Exception, /inline snapshot mismatch/) do
        Golden.with_settings(dir: temp_dir) do
          Golden.assert_inline("actual", "expected", "greeting", file: "spec/example_spec.cr", line: 7)
        end
      end
      if message = error.message
        message.should contain("Recorded a pending inline snapshot")
      end

      pending = Golden.pending_inline_snapshots(temp_dir)
      pending.size.should eq(1)
      pending.first.file.should eq("spec/example_spec.cr")
      pending.first.line.should eq(7)
      pending.first.name.should eq("greeting")
      pending.first.old_content.should eq("expected")
      pending.first.new_content.should eq("actual")
    end

    it "clears a stale pending record when the value matches again" do
      Golden.with_settings(dir: temp_dir) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("actual", "expected", file: "spec/example_spec.cr", line: 9)
        end
        # Simulate a later run: tracking resets between processes.
        Golden.reset_tracking!
        Golden.assert_inline("expected", "expected", file: "spec/example_spec.cr", line: 9)
      end
      Golden.pending_inline_snapshots(temp_dir).should be_empty
    end

    it "raises when the same file and line is asserted twice" do
      Golden.with_settings(dir: temp_dir) do
        Golden.assert_inline("same", "same", file: "spec/loop_spec.cr", line: 11)
        expect_raises(Exception, /ran more than once/) do
          Golden.assert_inline("same", "same", file: "spec/loop_spec.cr", line: 11)
        end
      end
    end

    it "allows repeated assertions inside allow_duplicates" do
      Golden.with_settings(dir: temp_dir) do
        Golden.allow_duplicates do
          Golden.assert_inline("same", "same", file: "spec/loop_spec.cr", line: 13)
          Golden.assert_inline("same", "same", file: "spec/loop_spec.cr", line: 13)
        end
      end
    end

    it "supports the assertion macro" do
      Golden.with_settings(dir: temp_dir) do
        Golden.assert_inline_snapshot("hello", "hello")
      end
    end

    it "drops pending records on reject" do
      Golden.with_settings(dir: temp_dir) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("actual", "expected", file: "spec/example_spec.cr", line: 15)
        end
        Golden.reject_inline_snapshots!
      end
      Golden.pending_inline_snapshots(temp_dir).should be_empty
      File.exists?(File.join(temp_dir, ".golden-inline.json")).should be_false
    end
  end

  describe "inline snapshot patcher" do
    root = File.join(Dir.tempdir, Random::Secure.hex(8))
    source = File.join(root, "spec/example_spec.cr")

    before_each do
      FileUtils.rm_rf(root)
      FileUtils.mkdir_p(File.dirname(source))
      Golden.reset_tracking!
    end

    after_each do
      FileUtils.rm_rf(root)
      Golden.reset_tracking!
    end

    it "patches a double-quoted literal through accept_inline!" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        results = Golden.accept_inline!(root, root: root)
        results.size.should eq(1)
        results.first.patched?.should be_true
      end

      File.read(source).should contain(%("new"))
      Golden.pending_inline_snapshots(root).should be_empty
    end

    it "accepts a single inline entry and leaves other entries pending" do
      other = File.join(root, "spec/other_spec.cr")
      FileUtils.mkdir_p(File.dirname(other))
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))
      File.write(other, %(Golden.assert_inline_snapshot(value, "keep")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("changed", "keep", file: "spec/other_spec.cr", line: 1, root: root)
        end

        entry = Golden.pending_inline_snapshots(root).find! { |item| item.file == "spec/example_spec.cr" }
        Golden.accept_inline_entry(entry, root, root: root).patched?.should be_true
      end

      File.read(source).should contain(%("new"))
      File.read(other).should contain(%("keep"))
      remaining = Golden.pending_inline_snapshots(root)
      remaining.size.should eq(1)
      remaining.first.file.should eq("spec/other_spec.cr")
    end

    it "rejects a single inline entry without touching the source" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        entry = Golden.pending_inline_snapshots(root).first
        Golden.reject_inline_entry(entry, root)
      end

      File.read(source).should contain(%("old"))
      Golden.pending_inline_snapshots(root).should be_empty
    end

    it "patches a percent literal" do
      File.write(source, "Golden.assert_inline_snapshot(value, %(old))\n")

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        Golden.accept_inline!(root, root: root).first.patched?.should be_true
      end

      File.read(source).should contain(%("new"))
    end

    it "preserves CRLF line endings" do
      File.write(source, "Golden.assert_inline_snapshot(value, \"old\")\r\n")

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        Golden.accept_inline!(root, root: root).first.patched?.should be_true
      end

      File.read(source).should eq("Golden.assert_inline_snapshot(value, \"new\")\r\n")
    end

    it "keeps the registry when no literal matches the old value" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "different", file: "spec/example_spec.cr", line: 1, root: root)
        end
        results = Golden.accept_inline!(root, root: root)
        results.first.patched?.should be_false
        if error = results.first.error
          error.should contain("expected exactly one")
        end
      end

      File.read(source).should contain(%("old"))
      Golden.pending_inline_snapshots(root).size.should eq(1)
    end

    it "refuses multi-line values" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("a\nb", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        results = Golden.accept_inline!(root, root: root)
        results.first.patched?.should be_false
        if error = results.first.error
          error.should contain("multi-line")
        end
      end
    end

    it "refuses files outside the project root" do
      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "../outside_spec.cr", line: 1, root: root)
        end
        results = Golden.accept_inline!(root, root: root)
        results.first.patched?.should be_false
        if error = results.first.error
          error.should contain("outside the project root")
        end
      end
    end

    it "reports patches without writing on dry_run" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root) do
        expect_raises(Exception, /inline snapshot mismatch/) do
          Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
        end
        results = Golden.accept_inline!(root, root: root, dry_run: true)
        results.first.patched?.should be_true
      end

      File.read(source).should contain(%("old"))
      Golden.pending_inline_snapshots(root).size.should eq(1)
    end

    it "patches automatically in update mode" do
      File.write(source, %(Golden.assert_inline_snapshot(value, "old")\n))

      Golden.with_settings(dir: root, update_mode: Golden::UpdateMode::Always) do
        Golden.assert_inline("new", "old", file: "spec/example_spec.cr", line: 1, root: root)
      end

      File.read(source).should contain(%("new"))
      Golden.pending_inline_snapshots(root).should be_empty
    end
  end
end
