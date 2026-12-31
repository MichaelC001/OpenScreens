#!/usr/bin/env ruby
# What the App Store says of the iPhone and iPad app, from
# docs/app-store/listing.yml.
#
#   scripts/app-store-listing.rb            hold it against Apple's limits
#   scripts/app-store-listing.rb compare    and show what App Store Connect has instead
#   scripts/app-store-listing.rb send       and put it there
#
# "send" writes to the version that is being prepared and to nothing else. It
# submits nothing for review and sets no price. The last two need an App Store
# Connect API key, named as for scripts/release-ios.sh:
#
#   APP_STORE_CONNECT_KEY=/path/to/AuthKey_<key id>.p8 \
#   APP_STORE_CONNECT_ISSUER=<issuer id> scripts/app-store-listing.rb compare
require "base64"
require "json"
require "net/http"
require "openssl"
require "yaml"

ROOT = File.expand_path("..", __dir__)
LISTING = YAML.load_file(File.join(ROOT, "docs/app-store/listing.yml"))
BUNDLE_ID = "com.burakgon.openscreens"
ALLOWANCE = "Packages/OpenScreensKit/Sources/OpenScreensCore/Pro/HighPerformanceAllowance.swift"

# Apple's limits: characters, but for the notes, which are counted in bytes.
TEXT_LIMITS = {"name" => 2..30, "subtitle" => 0..30, "promotionalText" => 0..170,
               "keywords" => 1..100, "description" => 10..4000, "whatsNew" => 4..4000}
PURCHASE_LIMITS = {"name" => 2..30, "description" => 1..45}
NOTES_LIMIT = 4000

# What belongs to the app, and what to the version that is being prepared.
APP_FIELDS = %w[name subtitle privacyPolicyUrl]
VERSION_FIELDS = %w[description keywords promotionalText supportUrl marketingUrl whatsNew]

# What App Review is told, with what the version was tried on at the end.
def review_notes
  tried = LISTING["review"]["testedOn"] || []
  return LISTING["review"]["notes"] if tried.empty?
  [LISTING["review"]["notes"], "", "TESTED ON", *tried.map { |device| "- #{device}" }].join("\n")
end

def problems
  found = []
  limits = lambda do |where, texts, allowed|
    allowed.each do |field, range|
      next unless texts[field]
      length = texts[field].length
      found << "#{where} #{field}: #{length} characters, of #{range.min} to #{range.max}" unless range.cover?(length)
    end
  end
  LISTING["languages"].each { |language, texts| limits.(language, texts, TEXT_LIMITS) }
  LISTING["purchases"].each do |purchase|
    purchase["languages"].each { |language, texts| limits.("#{purchase["productId"]} #{language}", texts, PURCHASE_LIMITS) }
  end
  {"review notes" => review_notes, "purchase note" => LISTING["purchaseNote"]}.each do |name, text|
    found << "#{name}: #{text.bytesize} bytes, of #{NOTES_LIMIT}" if text.bytesize > NOTES_LIMIT
  end
  project = File.read(File.join(ROOT, "Config/Base.xcconfig"))[/^MARKETING_VERSION *= *(\S+)/, 1]
  found << "the listing is for #{LISTING["version"]} and the app is #{project}" unless project == LISTING["version"]
  # A page that promises more than the app gives is turned down, and it is
  # what a refund is asked for.
  minutes = File.read(File.join(ROOT, ALLOWANCE))[/perDay: TimeInterval = (\d+) \* 60/, 1] or
    abort "#{ALLOWANCE} no longer says how many minutes there are in a day in the way this looks for."
  named = LISTING.to_s.scan(/(\d+)(?: min(?:utes?)?\b(?! left)|分钟)/).flatten.uniq
  found << "the listing speaks of #{named.join(", ")} minutes and the app gives #{minutes}" unless named == [minutes]
  found
end

# Talks to App Store Connect.
module Connect
  def self.token
    @token ||= begin
      path = ENV["APP_STORE_CONNECT_KEY"] or abort "Set APP_STORE_CONNECT_KEY to the key file, AuthKey_<key id>.p8."
      issuer = ENV["APP_STORE_CONNECT_ISSUER"] or abort "Set APP_STORE_CONNECT_ISSUER to the key's issuer ID."
      encode = ->(data) { Base64.urlsafe_encode64(data, padding: false) }
      header = {alg: "ES256", kid: File.basename(path, ".p8").sub("AuthKey_", ""), typ: "JWT"}
      claims = {iss: issuer, iat: Time.now.to_i, exp: Time.now.to_i + 900, aud: "appstoreconnect-v1"}
      signed = [header, claims].map { |part| encode.(part.to_json) }.join(".")
      signature = OpenSSL::PKey.read(File.read(path)).sign(OpenSSL::Digest.new("SHA256"), signed)
      halves = OpenSSL::ASN1.decode(signature).value.map { |half| half.value.to_s(2).rjust(32, "\0") }
      "#{signed}.#{encode.(halves.join)}"
    end
  end

  def self.request(kind, path, body = nil)
    uri = URI("https://api.appstoreconnect.apple.com#{path}")
    request = kind.new(uri, "Authorization" => "Bearer #{token}", "Content-Type" => "application/json")
    request.body = body.to_json if body
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true) { |http| http.request(request) }
    answer = response.body.to_s.empty? ? {} : JSON.parse(response.body)
    return answer if response.is_a?(Net::HTTPSuccess)
    reasons = (answer["errors"] || []).map { |error| error["detail"] || error["title"] }
    abort "App Store Connect said #{response.code} to #{path}: #{reasons.join(" ")}"
  end

  def self.get(path)
    request(Net::HTTP::Get, path)["data"]
  end

  def self.patch(path, item, attributes)
    request(Net::HTTP::Patch, path, data: {type: item["type"], id: item["id"], attributes: attributes})
  end
end

# One thing in App Store Connect, and what the listing has for it.
Change = Struct.new(:title, :path, :item, :wanted) do
  def differing
    wanted.reject { |field, value| value.nil? || item["attributes"][field].to_s == value.to_s }
  end
end

def changes
  app = Connect.get("/v1/apps?filter[bundleId]=#{BUNDLE_ID}").first or abort "App Store Connect has no #{BUNDLE_ID}."
  version = Connect.get("/v1/apps/#{app["id"]}/appStoreVersions?filter[platform]=IOS&limit=50")
    .find { |candidate| %w[PREPARE_FOR_SUBMISSION REJECTED METADATA_REJECTED DEVELOPER_REJECTED]
      .include?(candidate["attributes"]["appVersionState"]) } or abort "No version is being prepared. Make one first."
  found = [Change.new("version", "/v1/appStoreVersions/#{version["id"]}", version,
    {"versionString" => LISTING["version"], "copyright" => LISTING["copyright"]})]

  info = Connect.get("/v1/apps/#{app["id"]}/appInfos")
    .find { |candidate| candidate["attributes"]["state"] != "READY_FOR_DISTRIBUTION" }
  languages = lambda do |title, items, path, texts, fields|
    texts.each do |language, wanted|
      item = items.find { |candidate| candidate["attributes"]["locale"] == language } or
        abort "App Store Connect has no #{language} for the #{title}. Add the language there first."
      found << Change.new("#{title} #{language}", "#{path}/#{item["id"]}", item, wanted.slice(*fields))
    end
  end
  languages.("app", Connect.get("/v1/appInfos/#{info["id"]}/appInfoLocalizations"),
    "/v1/appInfoLocalizations", LISTING["languages"], APP_FIELDS)
  languages.("version", Connect.get("/v1/appStoreVersions/#{version["id"]}/appStoreVersionLocalizations"),
    "/v1/appStoreVersionLocalizations", LISTING["languages"], VERSION_FIELDS)

  # What is paid for once and what renews are two kinds of product there.
  products = Connect.get("/v1/apps/#{app["id"]}/inAppPurchasesV2?limit=50")
    .map { |item| [item, "/v2/inAppPurchases", "inAppPurchaseLocalizations"] }
  Connect.get("/v1/apps/#{app["id"]}/subscriptionGroups?limit=50").each do |group|
    products += Connect.get("/v1/subscriptionGroups/#{group["id"]}/subscriptions?limit=50")
      .map { |item| [item, "/v1/subscriptions", "subscriptionLocalizations"] }
  end
  LISTING["purchases"].each do |purchase|
    product = purchase["productId"]
    item, path, texts = products.find { |candidate, *| candidate["attributes"]["productId"] == product } ||
      abort("App Store Connect has no product #{product}.")
    title = product.split(".").last
    found << Change.new(title, "#{path}/#{item["id"]}", item, {"reviewNote" => LISTING["purchaseNote"]})
    languages.(title, Connect.get("#{path}/#{item["id"]}/#{texts}"), "/v1/#{texts}", purchase["languages"], PURCHASE_LIMITS.keys)
  end

  review = Connect.get("/v1/appStoreVersions/#{version["id"]}/appStoreReviewDetail") or
    abort "Fill in the contact for App Review on the version's page first."
  found << Change.new("review", "/v1/appStoreReviewDetails/#{review["id"]}", review,
    {"demoAccountRequired" => LISTING["review"]["demoAccountRequired"], "notes" => review_notes})
  found
end

action = ARGV.first || "check"
abort "Usage: scripts/app-store-listing.rb [check|compare|send]" unless %w[check compare send].include?(action)
abort problems.join("\n") unless problems.empty?
puts "Within Apple's limits. The review notes take #{review_notes.bytesize} of #{NOTES_LIMIT} bytes."
# Nobody but whoever has the devices in hand can say this, and App Review
# asks for it.
if (LISTING["review"]["testedOn"] || []).empty?
  puts "Before this version goes to App Review, say in the listing, under review: testedOn, which " \
    "devices and systems it was tried on, and send it again. The notes are without it now."
end
exit if action == "check"

differing = changes.reject { |change| change.differing.empty? }
puts "App Store Connect has all of it." if differing.empty?
differing.each do |change|
  change.differing.each do |field, value|
    # The first line that is another, of texts that may have many.
    there, here = [change.item["attributes"][field], value].map { |text| text.to_s.lines.map(&:chomp) }
    line = [there.length, here.length].max.times.find { |index| there[index] != here[index] } || 0
    puts "\n#{change.title} #{field}#{", line #{line + 1}" if line > 0}"
    puts "  there: #{there[line].to_s[0, 100].inspect}"
    puts "  here:  #{here[line].to_s[0, 100].inspect}"
  end
  next unless action == "send"
  Connect.patch(change.path, change.item, change.differing)
  puts "  sent"
end
