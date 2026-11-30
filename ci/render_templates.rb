# Renders the app's ERB templates the way Open OnDemand does and checks the
# result, for site.yml.example and ci/site.alt.yml.
#
# Usage: ruby ci/render_templates.rb   (from the repository root)

require "erb"
require "yaml"
require "json"
require "pathname"
require "tmpdir"
require "open3"

ROOT = File.expand_path("..", __dir__)
SITE_CONFIGS = [File.join(ROOT, "site.yml.example"), File.join(ROOT, "ci/site.alt.yml")].freeze

$failures = 0
$checks = 0

def check(what, ok)
  $checks += 1
  if ok
    puts "    ok:   #{what}"
  else
    $failures += 1
    puts "    FAIL: #{what}"
  end
end

# An object whose methods are the form values / session helpers a template
# sees in Open OnDemand.
class Context
  def initialize(values)
    values.each { |name, value| define_singleton_method(name) { value } }
  end

  def get_binding
    binding
  end
end

def render(file, context = Context.new({}))
  ERB.new(File.read(File.join(ROOT, file)), trim_mode: "-").result(context.get_binding)
end

SITE_CONFIGS.each do |site_path|
  site = YAML.safe_load(File.read(site_path), aliases: true)
  ENV["OOD_CODE_TUNNEL_SITE_CONFIG"] = site_path
  puts "* #{File.basename(site_path)}"

  # form.yml.erb
  form = YAML.safe_load(render("form.yml.erb"))
  check("form: cluster is #{site['cluster']}", form["cluster"] == site["cluster"])
  fields = form["form"]
  check("form: fields #{fields.inspect}",
        (%w[custom_queue tunnel_hours num_cpus num_mem] - fields).empty?)
  check("form: gpu_count field present iff enabled",
        fields.include?("gpu_count") == (site.dig("gpu_count", "enabled") == true))
  options = form.dig("attributes", "custom_queue", "options")
  check("form: partition options match site.yml",
        options.map { |o| o[1] } == site["partitions"].map { |p| p["value"] })
  check("form: default partition is #{site['default_partition']}",
        form.dig("attributes", "custom_queue", "value") == site["default_partition"])
  site["partitions"].zip(options).each do |part, option|
    next unless part["form_options"]

    check("form: form_options of #{part['value']} kept",
          part["form_options"].all? { |k, v| option.any? { |o| o.is_a?(Hash) && o[k] == v } })
  end

  # submit.yml.erb, for every partition
  gpu_partitions = site.dig("gpu_count", "partitions") || []
  submit_cfg = site["submit"] || {}
  site["partitions"].each do |part|
    queue = part["value"]
    ctx = Context.new(custom_queue: queue, tunnel_hours: "8", num_cpus: "4", num_mem: "16", gpu_count: "1")
    submit = YAML.safe_load(render("submit.yml.erb", ctx))
    native = submit.dig("script", "native")
    want_gres = site.dig("gpu_count", "enabled") == true && gpu_partitions.include?(queue)
    check("submit #{queue}: GRES requested only on GPU partitions",
          native.any? { |a| a.start_with?("--gres=") } == want_gres)
    check("submit #{queue}: --gres=#{site.dig('gpu_count', 'gres')}:1", native.include?("--gres=#{site.dig('gpu_count', 'gres')}:1")) if want_gres
    if submit_cfg["partition_in_native"]
      check("submit #{queue}: partition in native args", native.include?("--partition=#{queue}"))
    else
      check("submit #{queue}: partition as queue_name", submit.dig("script", "queue_name") == queue)
    end
    want_time = submit_cfg["time_format"] == "minutes" ? "--time=480" : "--time=8:00:00"
    check("submit #{queue}: #{want_time}", native.include?(want_time))
    want_mem = submit_cfg["memory_format"] == "mib" ? "--mem=16384" : "--mem=16G"
    check("submit #{queue}: #{want_mem}", native.include?(want_mem))
    check("submit #{queue}: --cpus-per-task=4", native.include?("--cpus-per-task=4"))
    check("submit #{queue}: qos", native.include?("--qos=#{submit_cfg['qos']}")) if submit_cfg["qos"]
    (site["submit_native"] || []).each do |arg|
      check("submit #{queue}: extra native arg #{arg}", native.include?(arg))
    end
  end

  # template/form.sh.erb
  session = Struct.new(:staged_root).new(Pathname.new("/tmp/staged"))
  form_sh = render("template/form.sh.erb", Context.new(session: session))
  _, status = Open3.capture2e("bash", "-n", stdin_data: form_sh)
  check("form.sh: valid bash", status.success?)
  check("form.sh: OOD_STAGED_ROOT", form_sh.include?('OOD_STAGED_ROOT="/tmp/staged"'))
  check("form.sh: paths.code", form_sh.include?(%(OOD_CODE_PATH_OVERRIDE="#{site.dig('paths', 'code')}")))
  check("form.sh: paths.ttyd", form_sh.include?(%(OOD_TTYD_PATH_OVERRIDE="#{site.dig('paths', 'ttyd')}")))
end

# info.html.erb, for each tunnel state
puts "* info.html.erb"
Dir.mktmpdir do |dir|
  staged = Pathname.new(dir)
  states = { queued?: false, starting?: false, running?: true, completed?: false }
  cases = {
    "no status file yet" => [nil, ->(html) { html.include?("Waiting for tunnel login details") }],
    "waiting_login" => [
      { "status" => "waiting_login", "tunnel_name" => "123-node1", "mode" => "per-job",
        "login_url" => "https://github.com/login/device", "device_code" => "ABCD-1234" },
      ->(html) { html.include?("ABCD-1234") && html.include?("https://github.com/login/device") && html.include?("extra tunnel") },
    ],
    "tunnel_ready, default tunnel" => [
      { "status" => "tunnel_ready", "tunnel_name" => "alice-test", "mode" => "default" },
      ->(html) { html.include?("Tunnel appears ready") && html.include?("alice-test") && html.include?("default tunnel") },
    ],
  }
  cases.each do |name, (info, expect)|
    info_file = staged.join("tunnel-info.yml")
    info ? info_file.write(info.to_yaml) : (info_file.delete if info_file.exist?)
    html = render("info.html.erb", Context.new(states.merge(staged_root: staged)))
    check("info: #{name}", expect.call(html))
  end
end

puts
if $failures.zero?
  puts "All #{$checks} template checks passed."
else
  puts "#{$failures} of #{$checks} template checks failed."
  exit 1
end
