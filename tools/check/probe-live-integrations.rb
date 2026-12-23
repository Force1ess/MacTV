#!/usr/bin/env ruby
# Read-only live contract probe for Bilibili and Quark integrations.
# Never prints cookies, tokens, credentials, or local home paths.

require 'base64'
require 'json'
require 'net/http'
require 'time'
require 'uri'

ROOT = File.expand_path('../..', __dir__)
CRED_DIR = File.join(Dir.home, 'Library', 'Application Support', 'MTV', 'Credentials')
QUARK_PLAYBACK_HOST = /\A(?:video|dl-pc)(?:-[a-z0-9]+)+\.(?:drive|pds)\.quark\.cn\z/i
QUARK_DOWNLOAD_HOST = /\Adl-pc(?:-[a-z0-9]+)+\.(?:drive|pds)\.quark\.cn\z/i
VIDEO_EXT = /\.(?:mp4|mkv|mov|m4v|ts|m2ts|avi|webm)\z/i

def load_session(plugin_id)
  return nil unless Dir.exist?(CRED_DIR)
  Dir.children(CRED_DIR).each do |entry|
    decoded = begin
      Base64.decode64(entry)
    rescue StandardError
      ''
    end
    next unless decoded.end_with?("\n#{plugin_id}")
    data = JSON.parse(File.read(File.join(CRED_DIR, entry)))
    return data if data.is_a?(Hash) && data['pluginID'] == plugin_id
  end
  nil
rescue StandardError
  nil
end

def http_request(url, method: :get, headers: {}, body: nil, timeout: 15, max_redirects: 4)
  current = URI(url)
  (max_redirects + 1).times do
    http = Net::HTTP.new(current.host, current.port)
    http.use_ssl = current.scheme == 'https'
    http.open_timeout = timeout
    http.read_timeout = timeout
    req = method == :post ? Net::HTTP::Post.new(current.request_uri) : Net::HTTP::Get.new(current.request_uri)
    headers.each { |k, v| req[k] = v if v }
    if body
      req['Content-Type'] ||= 'application/json'
      req.body = body.is_a?(String) ? body : JSON.generate(body)
    end
    res = http.request(req)
    if %w[301 302 303 307 308].include?(res.code) && res['location']
      next_uri = URI.join(current, res['location'])
      # Never forward cookies across different hosts on redirect.
      headers = headers.reject { |k, _| k.downcase == 'cookie' } if next_uri.host != current.host
      current = next_uri
      method = :get if res.code == '303'
      body = nil if method == :get
      next
    end
    return [res, current]
  end
  raise 'Too many redirects'
end

def pick_bili_url(track)
  candidates = [track['baseUrl'] || track['base_url'] || ''] + Array(track['backupUrl'] || track['backup_url'])
  best = nil
  best_rank = 99
  candidates.each do |raw|
    next unless raw.is_a?(String) && !raw.empty?
    url = raw.sub(/\Ahttp:/, 'https:')
    m = url.match(%r{\Ahttps://((?:[a-zA-Z0-9-]+\.)*(?:bilivideo\.com|bilivideo\.cn|akamaized\.net|edge\.mountaintoys\.cn))(?::(?:443|4483|8082))?/})
    next unless m
    host = m[1].downcase
    rank = host.include?('mirrorhw') ? 3 : (host.include?('.mcdn.') || host.end_with?('edge.mountaintoys.cn')) ? 2 : 1
    if rank < best_rank
      best = url
      best_rank = rank
      break if rank == 1
    end
  end
  best
end

def probe_range_206(url, headers)
  res, final_uri = http_request(url, headers: headers.merge('Range' => 'bytes=0-1023'))
  code = res.code.to_i
  {
    ok: code == 206 || code == 200,
    httpStatus: code,
    host: final_uri.host,
    bytes: res.body ? res.body.bytesize : 0
  }
end

def probe_bilibili
  manifest = JSON.parse(File.read(File.join(ROOT, 'src/integrations/bilibili/manifest.json')))
  session = load_session('mtv.bilibili')
  cookie = session && session['cookie']
  headers = {
    'User-Agent' => manifest['requestUserAgent'],
    'Referer' => manifest['requestReferer'],
    'Accept' => 'application/json'
  }
  # Fetch public Bilibili device identifiers (buvid3/buvid4) just like MacTV runtime does
  spi_res, = http_request('https://api.bilibili.com/x/frontend/finger/spi', headers: headers)
  spi = JSON.parse(spi_res.body) rescue {}
  b3 = spi.dig('data', 'b_3')
  b4 = spi.dig('data', 'b_4')
  effective_cookie = cookie.to_s
  if b3 && !b3.empty? && !effective_cookie.include?('buvid3=')
    parts = []
    parts << effective_cookie unless effective_cookie.empty?
    parts << "buvid3=#{b3}"
    parts << "buvid4=#{b4}" if b4 && !b4.empty?
    effective_cookie = parts.join('; ')
  end
  auth_headers = effective_cookie.empty? ? headers : headers.merge('Cookie' => effective_cookie)
  result = {
    hasSession: !cookie.nil?,
    expiresInHours: session && session['expiresAt'] ? ((session['expiresAt'].to_f - Time.now.to_f) / 3600.0).round(1) : nil,
    checks: {}
  }

  # 1. Popular
  res, = http_request('https://api.bilibili.com/x/web-interface/popular?ps=5&pn=1', headers: auth_headers)
  pop = JSON.parse(res.body)
  sample_bv = pop.dig('data', 'list', 0, 'bvid')
  result[:checks][:popular] = { ok: res.code.to_i == 200 && pop['code'] == 0 && !sample_bv.nil?, httpStatus: res.code.to_i, code: pop['code'] }

  sleep 0.5
  # 2. Search (guards against HTTP 412)
  res, = http_request('https://api.bilibili.com/x/web-interface/search/type?search_type=video&page=1&keyword=mac', headers: auth_headers)
  sr = JSON.parse(res.body) rescue {}
  result[:checks][:search] = { ok: res.code.to_i == 200 && sr['code'] == 0, httpStatus: res.code.to_i, code: sr['code'] }

  # 3. Home feed (guards against -352)
  res, = http_request('https://api.bilibili.com/x/web-interface/wbi/index/top/feed/rcmd?fresh_type=3&ps=5&fresh_idx=1&fresh_idx_1h=1&feed_version=V8&homepage_ver=1&y_num=4&last_y_num=4', headers: auth_headers)
  hm = JSON.parse(res.body) rescue {}
  result[:checks][:home] = { ok: res.code.to_i == 200 && hm['code'] == 0, httpStatus: res.code.to_i, code: hm['code'] }

  # 4. Resolve & stream HTTP 206 check
  if sample_bv
    res, = http_request("https://api.bilibili.com/x/web-interface/view?bvid=#{sample_bv}", headers: headers)
    view = JSON.parse(res.body) rescue {}
    cid = view.dig('data', 'cid')
    if cid
      res, = http_request("https://api.bilibili.com/x/player/playurl?bvid=#{sample_bv}&cid=#{cid}&qn=80&fnval=144&fnver=0&fourk=1&platform=pc&high_quality=1", headers: auth_headers)
      play = JSON.parse(res.body) rescue {}
      video_track = Array(play.dig('data', 'dash', 'video')).find { |t| (t['codecid'].nil? || t['codecid'] == 7) && pick_bili_url(t) }
      audio_track = Array(play.dig('data', 'dash', 'audio')).find { |t| t['codecs'].to_s.start_with?('mp4a.') && pick_bili_url(t) }
      video_url = video_track ? pick_bili_url(video_track) : nil
      audio_url = audio_track ? pick_bili_url(audio_track) : nil
      stream_headers = { 'Referer' => 'https://www.bilibili.com/', 'User-Agent' => manifest['requestUserAgent'] }
      result[:checks][:videoStream] = video_url ? probe_range_206(video_url, stream_headers) : { ok: false, reason: 'no compatible video stream' }
      result[:checks][:audioStream] = audio_url ? probe_range_206(audio_url, stream_headers) : { ok: false, reason: 'no compatible audio stream' }
    else
      result[:checks][:videoStream] = { ok: false, reason: 'view missing cid' }
    end
  end

  result[:passed] = result[:checks].values.all? { |c| c[:ok] }
  result
rescue StandardError => e
  { passed: false, error: "#{e.class}: #{e.message}" }
end

def find_quark_video(headers, folder = '0', depth = 0)
  res, = http_request("https://drive.quark.cn/1/clouddrive/file/sort?pr=ucpro&fr=pc&pdir_fid=#{folder}&_page=1&_size=30&_fetch_total=1&fetch_all_file=1&_sort=file_type:asc,file_name:asc", headers: headers)
  data = JSON.parse(res.body) rescue {}
  return [nil, res.code.to_i, data['code']] unless res.code.to_i == 200 && data['code'] == 0
  list = Array(data.dig('data', 'list'))
  video = list.find { |f| f['file'] == true && (f['category'] == 1 || f['file_name'].to_s.match?(VIDEO_EXT)) }
  return [video, 200, 0] if video
  if depth < 2
    list.select { |f| f['file'] == false }.first(5).each do |sub|
      found, = find_quark_video(headers, sub['fid'], depth + 1)
      return [found, 200, 0] if found
    end
  end
  [nil, 200, 0]
end

def probe_quark
  manifest = JSON.parse(File.read(File.join(ROOT, 'src/integrations/quark/manifest.json')))
  session = load_session('mtv.quark')
  cookie = session && session['cookie']
  return { hasSession: false, passed: false, error: 'No local Quark session found' } unless cookie

  expires_in_h = session['expiresAt'] ? ((session['expiresAt'].to_f - Time.now.to_f) / 3600.0).round(1) : nil
  headers = {
    'User-Agent' => manifest['requestUserAgent'],
    'Referer' => manifest['requestReferer'],
    'Accept' => 'application/json',
    'Cookie' => cookie
  }
  result = {
    hasSession: true,
    expiresInHours: expires_in_h,
    expiryWarning: !expires_in_h.nil? && expires_in_h < 12.0,
    checks: {}
  }

  # 1. Root listing + find sample video
  video, http_code, api_code = find_quark_video(headers)
  result[:checks][:browse] = { ok: http_code == 200 && api_code == 0, httpStatus: http_code, code: api_code, foundSampleVideo: !video.nil? }

  if video
    fid = video['fid']
    # 2. Transcode API (file/v2/play)
    res, = http_request('https://drive.quark.cn/1/clouddrive/file/v2/play?pr=ucpro&fr=pc',
      method: :post, headers: headers, body: { fid: fid, resolutions: 'low,normal,high,super,2k,4k', supports: 'fmp4' })
    play = JSON.parse(res.body) rescue {}
    urls = Array(play.dig('data', 'video_list')).map { |v| v.dig('video_info', 'url') }.compact.reject(&:empty?)
    hosts = urls.map { |u| URI(u).host rescue nil }.compact.uniq
    all_hls = !urls.empty? && urls.all? { |u| u.match?(/\.m3u8(?:\z|\?)/i) }
    hosts_valid = hosts.all? { |h| h.match?(QUARK_PLAYBACK_HOST) }
    result[:checks][:transcodeAPI] = { ok: res.code.to_i == 200 && play['code'] == 0 && !urls.empty? && hosts_valid, httpStatus: res.code.to_i, code: play['code'], hosts: hosts, allHLS: all_hls, hostsMatchPolicy: hosts_valid }

    # 3. Original download API (file/download) + Range 206
    res, = http_request('https://drive.quark.cn/1/clouddrive/file/download?pr=ucpro&fr=pc',
      method: :post, headers: headers, body: { fids: [fid] })
    dl = JSON.parse(res.body) rescue {}
    dl_url = dl.dig('data', 0, 'download_url')
    dl_host = dl_url ? (URI(dl_url).host rescue nil) : nil
    host_ok = !dl_host.nil? && dl_host.match?(QUARK_DOWNLOAD_HOST)
    if dl_url && host_ok
      range_res = probe_range_206(dl_url, headers)
      result[:checks][:originalStream] = range_res.merge(hostMatchPolicy: true)
    else
      result[:checks][:originalStream] = { ok: false, httpStatus: res.code.to_i, code: dl['code'], host: dl_host, hostMatchPolicy: host_ok }
    end
  end

  result[:passed] = result[:checks].values.all? { |c| c[:ok] }
  result
rescue StandardError => e
  { passed: false, error: "#{e.class}: #{e.message}" }
end

report = {
  checkedAt: Time.now.utc.iso8601,
  bilibili: probe_bilibili,
  quark: probe_quark
}
report[:passed] = report[:bilibili][:passed] && report[:quark][:passed]
puts JSON.pretty_generate(report)
exit(report[:passed] ? 0 : 1)
