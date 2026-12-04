#!/usr/bin/env ruby
# Run the same upstream scenarios on both shells, or compare two completed runs.
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'pathname'
require 'psych'
require 'shellwords'
require 'zlib'

def read_results(file)
  records = Psych.safe_load(File.read(file))
  raise "Empty or invalid WebKit results in #{file}" unless records.is_a?(Array) && !records.empty?
  records.each_with_object({}) do |row, by_case|
    key = [row.fetch('path'), row.fetch('mode')]
    raise "Duplicate #{key.inspect} in #{file}" if by_case.key?(key)
    raise "Unexpected verdict for #{key.inspect}" unless %w[expected_pass unexpected_fail].include?(row.fetch('result'))
    by_case[key] = row
  end
end

FEATURES = {
  'Temporal' => '--useTemporal=1',
  'import-defer' => '--useImportDefer=1',
  'ShadowRealm' => '--useShadowRealm=1',
  'explicit-resource-management' => '--useExplicitResourceManagement=1'
}.freeze

def framework_identity(directory)
  library = File.realpath(File.join(directory, 'JavaScriptCore.framework', 'Versions', 'A', 'JavaScriptCore'))
  {path: library, sha256: Digest::SHA256.file(library).hexdigest}
end

def run_suite(driver, work, shell, jobs, native, features, paths, watchdog, revision, library_dir)
  FileUtils.mkdir_p(work)
  raise "Results already exist in #{work}" if File.exist?(File.join(work, 'test262-results'))
  command = [shell, '--useJIT=false', "--watchdog=#{watchdog}", *features.map { |name| FEATURES.fetch(name) }]
  framework = nil
  if native && library_dir
    framework = framework_identity(library_dir)
    # Set dyld variables inside the launcher, after the system shell has started.
    command = ['/usr/bin/env', "DYLD_FRAMEWORK_PATH=#{library_dir}", "DYLD_LIBRARY_PATH=#{library_dir}", *command]
  end
  if native
    output, status = Open3.capture2e(*command, '-e', 'print(!jscOptions().useJIT)')
    raise "Native JSC JIT check failed: #{output}" unless status.success? && output.strip == 'true'
  end
  wrapper = File.join(work, 'jsc')
  File.write(wrapper, "#!/bin/sh\nexec #{Shellwords.join(command)} \"$@\"\n")
  File.chmod(0o755, wrapper)
  log = File.join(work, 'driver.log')
  # WebKit builds an unquoted shell command internally. Use a local relative shell name.
  argv = [driver, '--jsc', './jsc', '--ignore-config', '--ignore-expectations',
          '--child-processes', jobs.to_s, '--no-progress']
  paths.each { |path| argv.concat(['--test-only', path]) }
  # The upstream Perl runner selects its report directory from PWD.
  ok = system({'PWD' => work}, *argv, chdir: work, out: log, err: [:child, :out])
  status = $?
  log_text = File.read(log)
  summary = log_text.scan(/^(\d+) tests run\s*$/).last
  raise "Incomplete WebKit run; see #{log}" unless (ok || status.exitstatus == 1) && summary
  raise "WebKit skipped files; see #{log}" unless log_text.match?(/^0 test files skipped$/)
  file = File.join(work, 'test262-results', 'results.yaml')
  raise "Upstream result missing; see #{log}" unless File.file?(file)
  receipt = {engine: native ? 'jsc' : 'swift', binary: shell, binary_sha256: Digest::SHA256.file(shell).hexdigest,
             argv: command, features: features.sort, watchdog_ms: watchdog, workers: jobs, webkit_revision: revision,
             jit_disabled_probe: native ? true : nil, results_sha256: Digest::SHA256.file(file).hexdigest}
  receipt[:framework] = framework if framework
  path = file + '.launcher.json'
  File.write(path + '.partial', JSON.pretty_generate(receipt) + "\n")
  File.rename(path + '.partial', path)
  [file, Integer(summary.first)]
end

def phase(root, path)
  raise "Invalid test path #{path.inspect}" unless path.start_with?('test/') && !path.split('/').include?('..')
  source = File.binread(File.join(root, 'JSTests/test262', path))
  metadata = source[%r{/\*---(.*?)---\*/}m, 1]
  return 'positive' unless metadata && metadata.match?(/^negative:\s*$/)
  metadata[/^\s+phase:\s*(\w+)/, 1] || 'negative'
end

def launcher_provenance(path, key, options, revision, launched)
  raise "Missing #{key} results: #{path}" unless File.file?(path)
  receipt_path = path + '.launcher.json'
  unless File.file?(receipt_path)
    raise "Cannot verify cached #{key} engine without a launcher record" if options[key] || (key == :jsc && options[:library_dir])
    return {source: 'cached_without_launcher_record'}
  end
  receipt = JSON.parse(File.read(receipt_path))
  raise "Cached #{key} results have a different content hash" unless receipt.fetch('results_sha256') == Digest::SHA256.file(path).hexdigest
  expected = [key.to_s, options[:features].sort, options[:watchdog]]
  raise "Incompatible #{key} launcher settings" unless receipt.values_at('engine', 'features', 'watchdog_ms') == expected
  raise "Incompatible #{key} WebKit revision" if revision && revision != receipt.fetch('webkit_revision')
  if !launched && options[key]
    raise "Incompatible cached #{key} executable" unless receipt.fetch('binary_sha256') == Digest::SHA256.file(options[key]).hexdigest
  end
  if key == :jsc && options[:library_dir]
    expected_framework = framework_identity(options[:library_dir])
    raise 'Incompatible native JSC framework' unless receipt.dig('framework', 'sha256') == expected_framework[:sha256]
  end
  raise 'Cached native JIT check missing' if key == :jsc && receipt['jit_disabled_probe'] != true
  receipt.merge('source' => launched ? 'launched' : 'cached_with_launcher_record')
end

def compare(options)
  out = File.expand_path(options.fetch(:out))
  root = File.realpath(options.fetch(:webkit))
  FileUtils.mkdir_p(out)
  paths = [:swift_results, :jsc_results].map { |key| options[key] }
  totals = [nil, nil]
  provenance = {}
  revision, _, status = Open3.capture3('git', '-C', root, 'rev-parse', 'HEAD')
  revision = status.success? ? revision.strip : nil
  driver = File.join(root, 'Tools/Scripts/test262-runner')
  engines = [:swift, :jsc]
  engines.each_with_index do |key, i|
    provenance[key] = launcher_provenance(paths[i], key, options, revision, false) if paths[i]
  end
  engines.each_with_index do |key, i|
    next if paths[i]
    binary = File.realpath(options.fetch(key))
    paths[i], totals[i] = run_suite(driver, File.join(out, key.to_s), binary, options[:jobs], key == :jsc, options[:features], options[:test_only], options[:watchdog], revision, options[:library_dir])
    provenance[key] = launcher_provenance(paths[i], key, options, revision, true)
  end
  swift, native = paths.map { |path| read_results(path) }
  raise 'The two runs have different scenario sets' unless swift.size == native.size && swift.keys.all? { |key| native.key?(key) }
  raise 'Driver total differs from per-case results' unless totals.compact.all? { |count| count == swift.size }
  requested = options[:test_only]
  unless requested.empty?
    included = swift.each_key.all? { |path,| requested.any? { |p| path == p || path.start_with?(p + '/') } }
    raise 'Results contain a case outside the requested paths' unless included
    present = swift.each_key.map(&:first).uniq
    requested.each do |p|
      raise "No scenarios for requested path #{p}" unless present.any? { |file| file == p || file.start_with?(p + '/') }
    end
  end
  counts = Hash.new(0)
  phases = {}
  by_phase = Hash.new { |hash, key| hash[key] = Hash.new(0) }
  outcomes = File.join(out, 'test262-cases.jsonl.gz')
  Zlib::GzipWriter.open(outcomes + ".partial") do |gz|
    swift.keys.sort.each do |key|
      s, j = swift.fetch(key), native.fetch(key)
      sp, jp = [s, j].map { |row| row.fetch('result') == 'expected_pass' }
      group = sp ? (jp ? 'both_pass' : 'swift_only_pass') : (jp ? 'jsc_only_pass' : 'both_fail')
      kind = phases[key.first] ||= phase(root, key.first)
      counts[group] += 1
      by_phase[kind][group] += 1
      gz.puts JSON.generate(path: key.first, mode: key.last, phase: kind, swift: s.fetch('result'), jsc: j.fetch('result'),
                            swift_diagnostic: s['output'].to_s.lines.first.to_s.chomp,
                            jsc_diagnostic: j['output'].to_s.lines.first.to_s.chomp)
    end
  end
  File.rename(outcomes + ".partial", outcomes)
  matches = counts['both_pass'] + counts['both_fail']
  report = {webkit_revision: revision, launcher_provenance: provenance, scenarios: swift.size, files: phases.size,
            matching_verdicts: matches, all_verdicts_match: matches == swift.size, all_scenarios_passed: counts['both_pass'] == swift.size,
            swift_passed: counts['both_pass'] + counts['swift_only_pass'], jsc_passed: counts['both_pass'] + counts['jsc_only_pass'],
            verdict_pairs: counts, verdict_pairs_by_test_phase: by_phase,
            results_sha256: {swift: Digest::SHA256.file(paths.first).hexdigest, jsc: Digest::SHA256.file(paths.last).hexdigest}}
  recorded = provenance.select { |_, entry| entry.key?('watchdog_ms') }
  unless recorded.empty?
    report['launcher_watchdog_ms'] = recorded.transform_values { |entry| entry.fetch('watchdog_ms') }
    unless options[:features].empty?
      report['launcher_features'] = recorded.transform_values { options[:features] }
    end
  end
  report['test_only'] = requested unless requested.empty?
  summary = File.join(out, 'test262-summary.json')
  File.write(summary + '.partial', JSON.pretty_generate(report) + "\n")
  File.rename(summary + '.partial', summary)
  puts JSON.pretty_generate(report)
  # A pair of upstream failures can hide two different behaviors.
  options[:match_verdicts] ? report[:all_verdicts_match] : report[:all_scenarios_passed]
end

options = {jobs: 8, features: [], test_only: [], watchdog: 10_000}
parser = OptionParser.new do |p|
  p.banner = 'Usage: ruby Tools/compare_test262.rb --webkit PATH --output DIR (--swift-shell PATH | --swift-results FILE) (--jsc PATH | --jsc-results FILE)'
  p.on('--webkit PATH') { |v| options[:webkit] = v }
  p.on('--output DIR') { |v| options[:out] = v }
  p.on('--jobs N', Integer) { |v| options[:jobs] = v }
  p.on('--match-verdicts', 'Succeed when both engines agree on each upstream verdict, including shared failures') { options[:match_verdicts] = true }
  p.on('--watchdog-ms N', Integer, 'Set the same CPU watchdog on both shells (default 10000, 0 disables it as in upstream Test262)') { |v| options[:watchdog] = v }
  p.on('--feature NAME', FEATURES.keys, 'Enable a proposal on each launched shell') { |v| options[:features] |= [v] }
  p.on('--test-only PATH', 'Select a Test262 file or directory (repeatable)') do |v|
    raise 'Expected a path under test/' unless v.start_with?('test/') && !v.split('/').include?('..')
    options[:test_only] |= [v.sub(%r{/+\z}, '')]
  end
  p.on('--swift-shell PATH') { |v| options[:swift] = v }
  p.on('--jsc PATH') { |v| options[:jsc] = v }
  p.on('--jsc-library-dir DIR', 'Use and verify a macOS WebKit build framework') { |v| options[:library_dir] = File.realpath(v) }
  p.on('--swift-results FILE') { |v| options[:swift_results] = v }
  p.on('--jsc-results FILE') { |v| options[:jsc_results] = v }
end
begin
  parser.parse!
  raise '--jobs must be positive' unless options[:jobs].positive?
  raise '--watchdog-ms must be in 0..4294967295' unless (0..0xffffffff).cover?(options[:watchdog])
  exit(compare(options) ? 0 : 1)
rescue StandardError => e
  warn e.message
  exit 2
end
