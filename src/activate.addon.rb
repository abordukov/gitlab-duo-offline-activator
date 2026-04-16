#!/usr/bin/env ruby
# encoding: utf-8
#
# AddOnPurchase activator — синхронизирует restrictions.add_on_products
# из license.json в таблицу subscription_add_on_purchases.
#
# Запускается ВНУТРИ gitlab-контейнера через gitlab-rails runner:
#   docker cp src/activate.addon.rb gitlab-test:/tmp/activate.addon.rb
#   docker cp out/license.json      gitlab-test:/tmp/license.json
#   docker exec gitlab-test gitlab-rails runner /tmp/activate.addon.rb /tmp/license.json
#
# Нужен, потому что offline-лицензия не синхронизируется через Cloud Connector —
# restrictions.add_on_products остаются только в License#restrictions, но GitLab
# проверяет доступность add-on'ов по таблице subscription_add_on_purchases.

require 'json'

license_json_path = ARGV[0] || ENV['LICENSE_JSON']
if license_json_path.nil? || !File.exist?(license_json_path)
  puts "[!] license.json path required"
  puts "[!] usage: gitlab-rails runner activate.addon.rb /path/to/license.json"
  exit 1
end

data = JSON.parse(File.read(license_json_path))
addon_products = data.dig('restrictions', 'add_on_products') || {}
if addon_products.empty?
  puts "[i] no add_on_products in license, nothing to sync"
  exit 0
end

org = Organizations::Organization.first
if org.nil?
  puts "[!] no Organization found, aborting"
  exit 1
end

# имена в license.json vs внутренний каталог GitlabSubscriptions::AddOn
NAME_MAP = {
  'duo_pro'        => 'code_suggestions',
  'duo_enterprise' => 'duo_enterprise',
  'duo_amazon_q'   => 'duo_amazon_q'
}.freeze

known = GitlabSubscriptions::AddOn.pluck(:name)
puts "[i] known addons in this GitLab: #{known.inspect}"
puts "[i] organization: id=#{org.id} name=#{org.name}"

addon_products.each do |product_name, purchases|
  internal = NAME_MAP[product_name] || product_name
  addon = GitlabSubscriptions::AddOn.find_by(name: internal)
  unless addon
    puts "[!] '#{product_name}' -> '#{internal}' not in catalog, skipping"
    next
  end

  purchases.each do |purchase|
    ap = GitlabSubscriptions::AddOnPurchase.find_or_initialize_by(
      subscription_add_on_id: addon.id,
      namespace_id: nil
    )
    ap.quantity     = purchase['quantity']
    ap.expires_on   = Date.parse(purchase['expires_on']) if purchase['expires_on']
    ap.started_at   = Date.parse(purchase['started_on']) if purchase['started_on']
    ap.purchase_xid = purchase['purchase_xid'] if purchase['purchase_xid']
    ap.trial        = purchase.fetch('trial', false)
    ap.organization_id = org.id if ap.respond_to?(:organization_id=)

    if ap.save
      puts "[*] #{internal}: saved id=#{ap.id} qty=#{ap.quantity} expires=#{ap.expires_on}"
    else
      puts "[!] #{internal}: #{ap.errors.full_messages.inspect}"
    end
  end
end

puts "[*] current AddOnPurchases:"
GitlabSubscriptions::AddOnPurchase.all.each do |p|
  puts "    #{p.add_on.name}: qty=#{p.quantity} expires=#{p.expires_on} xid=#{p.purchase_xid.inspect}"
end
puts "[*] done"
