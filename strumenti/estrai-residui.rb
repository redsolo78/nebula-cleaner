#!/usr/bin/env ruby
# Ricava residui.tsv dalle ricette di Homebrew Cask (licenza BSD 2-Clause).
# Le ricette vengono solo analizzate con Ripper, mai eseguite.
#   git clone --depth 1 https://github.com/Homebrew/homebrew-cask
#   ruby strumenti/estrai-residui.rb homebrew-cask > residui.tsv
require "ripper"

STANDARD = ["~", "~/Library", "/Library", "/Applications", "~/Applications", "/", "/Users/Shared", "~/.config", "~/.local", "~/.cache",
            "~/.local/share", "~/.ssh", "~/Documents", "~/Desktop", "~/Downloads", "~/Movies", "~/Music", "~/Pictures"].freeze
BASES = ["Application Scripts", "Application Support", "Caches", "Containers", "Cookies", "Group Containers", "HTTPStorages", "LaunchAgents",
         "LaunchDaemons", "Logs", "Preferences", "Preferences/ByHost", "PrivilegedHelperTools", "Saved Application State", "WebKit",
         "Internet Plug-Ins", "PreferencePanes", "QuickLook", "Services", "Screen Savers", "Fonts", "Frameworks", "Extensions",
         "Application Support/CrashReporter", "Logs/DiagnosticReports", "Keychains", "Mail", "Messages", "Safari", "Calendars",
         "Audio", "Audio/Plug-Ins", "Audio/Plug-Ins/Components", "Audio/Plug-Ins/VST", "Audio/Plug-Ins/VST3", "Audio/Plug-Ins/HAL", "Audio/Presets",
         "Application Support/com.apple.sharedfilelist",
         "Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList.ApplicationRecentDocuments"].freeze

def str(node)
  return unless node.is_a?(Array) && node[0] == :string_literal
  (node[1][1..] || []).map { |p| p[0] == :@tstring_content ? p[1] : "*" }.join
end

def strings(node, out = [])
  return out unless node.is_a?(Array)
  s = str(node)
  return out << s if s
  node.each { |c| strings(c, out) }
  out
end

def commands(node, out = [])
  return out unless node.is_a?(Array)
  out << [node[1][1], node[2]] if node[0] == :command && node[1].is_a?(Array)
  node.each { |c| commands(c, out) }
  out
end

def pairs(node, out = [])
  return out unless node.is_a?(Array)
  if node[0] == :assoc_new && node[1].is_a?(Array) && node[1][0] == :@label
    out << [node[1][1].chomp(":"), node[2]]
  else
    node.each { |c| pairs(c, out) }
  end
  out
end

GENERIC = /\b(com|org|net|io|app|dev|me|co|de|it|fr|uk|eu|ai|us|group|plist|savedstate|binarycookies|logs?|sfl\d*|ips|crash|diag|helper|agent|daemon|update[rd]?|service|apple|macos|osx|mac|desktop|client|main|electron|github|shipit|bundle|lockfile|db|txt|json|xml)\b/

# "*.plist" prenderebbe i file di tutte le app: oltre al jolly deve restare un nome vero
def specific?(component)
  component.downcase.delete("*").gsub(/[^a-z0-9]+/, " ").gsub(GENERIC, " ").delete("^a-z0-9").length >= 3
end

def usable?(path)
  return false unless path.start_with?("~/", "/Library/", "/Users/Shared/", "/opt/", "/usr/local/")
  return false if path.include?("..") || path.match?(/[\t\n\\\[\]{}?]/)
  return false if STANDARD.include?(path) || path.split("/").any? { |c| c.match?(/\A[*.]+\z/) }
  rel = path.sub(%r{\A(~|)/Library/}, "")
  return false if rel != path && (BASES.include?(rel) || rel.start_with?("Keychains/"))
  # un jolly va bene solo se accompagnato da un nome riconoscibile
  path.split("/").all? { |c| !c.include?("*") || specific?(c) }
end

root = ARGV[0] or abort "uso: estrai-residui.rb CARTELLA_HOMEBREW_CASK"
rows = []
failed = []
$stdout.set_encoding("UTF-8")
Dir[File.join(root, "Casks/**/*.rb")].sort.each do |file|
  token = File.basename(file, ".rb")
  tree = Ripper.sexp(File.read(file, encoding: "UTF-8"))
  unless tree
    failed << token
    next
  end
  apps, ids, paths = [], [], []
  commands(tree).each do |name, args|
    case name
    when "app"
      list = strings(args)
      target = pairs(args).assoc("target")
      list = strings(target[1]) if target
      apps.concat(list.select { |s| s.end_with?(".app") }.map { |s| File.basename(s) })
    when "zap", "uninstall"
      pairs(args).each do |key, value|
        list = strings(value)
        case key
        when "trash", "delete"
          paths.concat(list)
          apps.concat(list.grep(%r{\A/Applications/[^*]+\.app\z}).map { |s| File.basename(s) })
        when "quit" then ids.concat(list)
        when "launchctl"
          list.each { |l| paths.push("~/Library/LaunchAgents/#{l}.plist", "/Library/LaunchAgents/#{l}.plist", "/Library/LaunchDaemons/#{l}.plist") }
        end
      end
    end
  end
  apps = apps.map { |a| a.delete_suffix(".app") }.reject { |a| a.include?("*") || a.include?("\t") }.uniq
  paths = paths.map { |p| p.chomp("/") }.select { |p| usable?(p) }.reject { |p| p.end_with?(".app") && p.start_with?("/Applications") }.uniq
  ids = ids.reject { |i| i.include?("*") }.uniq
  apps.each do |a|
    ids.each { |i| rows << [a, token, "ID", i] }
    paths.each { |p| rows << [a, token, "P", p] }
  end
end
puts "# Residui per app, dalle ricette di Homebrew Cask. Copyright (c) 2013-present, Homebrew contributors. BSD 2-Clause, vedi LICENSE-homebrew-cask.txt"
puts "# Aggiornato: #{Time.now.utc.strftime("%Y-%m-%d")}"
rows.uniq.sort.each { |r| puts r.join("\t") }
warn "Ricette non lette: #{failed.size} (#{failed.first(5).join(", ")})" unless failed.empty?
