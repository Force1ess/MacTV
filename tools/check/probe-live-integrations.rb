#!/usr/bin/env ruby
# Read-only live contract probe for Bilibili (Top N + vertical videos) and Quark (multi-format containers).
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
VIDEO_EXT = /\.(?:mp4|mkv|mov|m4v|ts|m2ts|avi|webm|flv|rmvb|wmv|mpg|mpeg)\z/i

BILI_COUNT = begin
  idx = ARGV.index('--count')
  idx && ARGV[idx + 1] ? [[ARGV[idx + 1].to_i, 1].max, 25].min : 20
end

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

def valid_fmp4_prefix?(bytes)
  return false unless bytes && bytes.bytesize >= 64
  return false unless bytes.byteslice(4, 4) == 'ftyp'
  off = 0
  seen = {}
  while off + 8 <= bytes.bytesize
    size = bytes.byteslice(off, 4).unpack1('N')
    type = bytes.byteslice(off + 4, 4)
    hdr = 8
    if size == 1 && off + 16 <= bytes.bytesize
      size = bytes.byteslice(off + 8, 8).unpack1('Q>')
      hdr = 16
    end
    break if size < hdr || off + size > bytes.bytesize
    seen[type] = true
    break if type == 'moof' || type == 'mdat'
    off += size
  end
  seen['ftyp'] && seen['moov'] && seen['sidx']
end

def valid_matroska_prefix?(bytes)
  return false unless bytes && bytes.bytesize >= 32
  bytes.byteslice(0, 4) == "\x1A\x45\xDF\xA3".b && bytes.byteslice(0, 4096).include?('matroska'.b)
end

def valid_mp4_prefix?(bytes)
  return false unless bytes && bytes.bytesize >= 16
  bytes.byteslice(4, 4) == 'ftyp'
end

def probe_range_206(url, headers, max_bytes: 1024)
  res, final_uri = http_request(url, headers: headers.merge('Range' => "bytes=0-#{max_bytes - 1}"))
  code = res.code.to_i
  body = res.body || ''.b
  {
    ok: (code == 206 || code == 200) && body.bytesize > 0,
    httpStatus: code,
    host: final_uri.host,
    port: final_uri.port,
    bytes: body.bytesize,
    body: body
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

  # 1. Popular Top N
  res, = http_request("https://api.bilibili.com/x/web-interface/popular?ps=#{BILI_COUNT}&pn=1", headers: auth_headers)
  pop = JSON.parse(res.body)
  pop_list = Array(pop.dig('data', 'list')).first(BILI_COUNT)
  result[:checks][:popular] = { ok: res.code.to_i == 200 && pop['code'] == 0 && !pop_list.empty?, httpStatus: res.code.to_i, code: pop['code'], count: pop_list.length }

  sleep 0.3
  # 2. Search (anti-412 check)
  res, = http_request('https://api.bilibili.com/x/web-interface/search/type?search_type=video&page=1&keyword=mac', headers: auth_headers)
  search = JSON.parse(res.body) rescue {}
  result[:checks][:search] = { ok: res.code.to_i == 200 && search['code'] == 0, httpStatus: res.code.to_i, code: search['code'] }

  sleep 0.3
  # 3. Home feed
  res, = http_request('https://api.bilibili.com/x/web-interface/wbi/index/top/feed/rcmd?fresh_type=3&ps=10&fresh_idx=1&fresh_idx_1h=1&feed_version=V8&homepage_ver=1&y_num=4&last_y_num=4', headers: auth_headers)
  home = JSON.parse(res.body) rescue {}
  result[:checks][:home] = { ok: res.code.to_i == 200 && home['code'] == 0, httpStatus: res.code.to_i, code: home['code'] }

  # 4. Batch resolve + fMP4 prefix & HTTP 206 verification across Top N Popular (explicitly tracking vertical videos)
  stream_headers = { 'Referer' => 'https://www.bilibili.com/', 'User-Agent' => manifest['requestUserAgent'] }
  passed_count = 0
  vertical_checked = 0
  vertical_passed = 0
  ports_seen = {}
  failures = []

  pop_list.each do |entry|
    bvid = entry['bvid']
    cid = entry['cid']
    dim = entry['dimension'] || {}
    is_vertical = dim['height'].to_i > dim['width'].to_i && dim['width'].to_i > 0
    vertical_checked += 1 if is_vertical
    begin
      unless cid
        vres, = http_request("https://api.bilibili.com/x/web-interface/view?bvid=#{bvid}", headers: auth_headers)
        vjson = JSON.parse(vres.body)
        cid = vjson.dig('data', 'cid')
      end
      pres, = http_request("https://api.bilibili.com/x/player/playurl?bvid=#{bvid}&cid=#{cid}&qn=120&fnval=144&fnver=0&fourk=1&platform=pc&high_quality=1", headers: auth_headers)
      play = JSON.parse(pres.body)
      dash = play.dig('data', 'dash') || {}
      v_track = Array(dash['video']).find { |v| (v['codecid'].nil? || v['codecid'] == 7) && pick_bili_url(v) }
      a_track = Array(dash['audio']).find { |a| a['codecs'].to_s.start_with?('mp4a.') && pick_bili_url(a) }
      v_url = v_track ? pick_bili_url(v_track) : nil
      a_url = a_track ? pick_bili_url(a_track) : nil
      unless v_url && a_url
        failures << { bvid: bvid, vertical: is_vertical, reason: v_url ? 'no compatible audio URL' : 'no compatible video URL' }
        next
      end
      vp = probe_range_206(v_url, stream_headers, max_bytes: 65_536)
      ap = probe_range_206(a_url, stream_headers, max_bytes: 65_536)
      ports_seen[vp[:port]] = true if vp[:port]
      ports_seen[ap[:port]] = true if ap[:port]
      v_ok = vp[:ok] && valid_fmp4_prefix?(vp[:body])
      a_ok = ap[:ok] && valid_fmp4_prefix?(ap[:body])
      if v_ok && a_ok
        passed_count += 1
        vertical_passed += 1 if is_vertical
      else
        failures << { bvid: bvid, vertical: is_vertical, vHTTP: vp[:httpStatus], aHTTP: ap[:httpStatus], vFmp4: v_ok, aFmp4: a_ok }
      end
    rescue StandardError => e
      failures << { bvid: bvid, vertical: is_vertical, reason: e.message }
    end
  end

  result[:checks][:batchStreams] = {
    ok: !pop_list.empty? && passed_count == pop_list.length,
    checked: pop_list.length,
    passed: passed_count,
    verticalChecked: vertical_checked,
    verticalPassed: vertical_passed,
    portsObserved: ports_seen.keys.sort,
    failures: failures.first(5)
  }

  result[:passed] = result[:checks].values.all? { |c| c[:ok] }
  result
rescue StandardError => e
  { passed: false, error: "#{e.class}: #{e.message}" }
end

def collect_quark_samples(headers, max_folders: 50)
  by_ext = {}
  queue = [['0', 0]]
  visited = 0
  root_http = 0
  root_code = nil
  while !queue.empty? && visited < max_folders
    folder, depth = queue.shift
    visited += 1
    res, = http_request("https://drive.quark.cn/1/clouddrive/file/sort?pr=ucpro&fr=pc&pdir_fid=#{folder}&_page=1&_size=50&_fetch_total=1&fetch_all_file=1&_sort=file_type:asc,file_name:asc", headers: headers)
    data = JSON.parse(res.body) rescue {}
    if visited == 1
      root_http = res.code.to_i
      root_code = data['code']
    end
    next unless res.code.to_i == 200 && data['code'] == 0
    Array(data.dig('data', 'list')).each do |f|
      if f['file'] == false && depth < 3
        queue << [f['fid'], depth + 1]
      elsif f['file'] == true && (f['category'] == 1 || f['file_name'].to_s.match?(VIDEO_EXT))
        ext = File.extname(f['file_name'].to_s).downcase
        ext = '(none)' if ext.empty?
        by_ext[ext] ||= f
      end
    end
    break if by_ext.key?('.mkv') && by_ext.key?('.mp4') && by_ext.size >= 3
  end
  [by_ext, root_http, root_code, visited]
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

  by_ext, http_code, api_code, visited = collect_quark_samples(headers)
  result[:checks][:browse] = {
    ok: http_code == 200 && api_code == 0 && !by_ext.empty?,
    httpStatus: http_code,
    code: api_code,
    foldersScanned: visited,
    extensionsFound: by_ext.keys.sort
  }

  by_ext.each do |ext, file|
    fid = file['fid']
    key = :"format_#{ext.gsub(/[^a-z0-9]/i, '')}"
    if ext == '.mkv'
      # Verify original Matroska download stream (MPV path)
      res, = http_request('https://drive.quark.cn/1/clouddrive/file/download?pr=ucpro&fr=pc',
        method: :post, headers: headers, body: { fids: [fid] })
      dl = JSON.parse(res.body) rescue {}
      dl_url = dl.dig('data', 0, 'download_url')
      dl_host = dl_url ? (URI(dl_url).host rescue nil) : nil
      host_ok = !dl_host.nil? && dl_host.match?(QUARK_DOWNLOAD_HOST)
      if dl_url && host_ok
        p = probe_range_206(dl_url, headers, max_bytes: 8192)
        mkv_ok = valid_matroska_prefix?(p[:body])
        result[:checks][key] = { ok: p[:ok] && mkv_ok, ext: ext, mode: 'original-matroska', httpStatus: p[:httpStatus], host: p[:host], matroskaMagic: mkv_ok }
      else
        result[:checks][key] = { ok: false, ext: ext, mode: 'original-matroska', host: dl_host, hostMatchPolicy: host_ok }
      end
    else
      # Verify v2/play (progressive MP4 or VOD HLS) + host policy
      res, = http_request('https://drive.quark.cn/1/clouddrive/file/v2/play?pr=ucpro&fr=pc',
        method: :post, headers: headers, body: { fid: fid, resolutions: 'low,normal,high,super,2k,4k', supports: 'fmp4' })
      play = JSON.parse(res.body) rescue {}
      urls = Array(play.dig('data', 'video_list')).select { |v| v['accessable'] != false && v.dig('video_info', 'success') != false }
        .map { |v| v.dig('video_info', 'url') }.compact.reject(&:empty?)
      hosts = urls.map { |u| URI(u).host rescue nil }.compact.uniq
      hosts_ok = !hosts.empty? && hosts.all? { |h| h.match?(QUARK_PLAYBACK_HOST) }
      prog = urls.find { |u| !u.match?(/\.m3u8(?:\z|\?)/i) }
      if prog && hosts_ok
        p = probe_range_206(prog, headers, max_bytes: 8192)
        mp4_ok = valid_mp4_prefix?(p[:body])
        result[:checks][key] = { ok: p[:ok] && mp4_ok, ext: ext, mode: 'progressive-mp4', httpStatus: p[:httpStatus], host: p[:host], mp4Magic: mp4_ok }
      elsif !urls.empty? && hosts_ok
        m3u8_res, m3u8_uri = http_request(urls[0], headers: headers)
        m3u8_ok = m3u8_res.code.to_i == 200 && m3u8_res.body.to_s.start_with?('#EXTM3U')
        result[:checks][key] = { ok: m3u8_ok, ext: ext, mode: 'remote-hls', httpStatus: m3u8_res.code.to_i, host: m3u8_uri.host, validM3U8: m3u8_ok }
      else
        result[:checks][key] = { ok: false, ext: ext, mode: 'v2/play', httpStatus: res.code.to_i, code: play['code'], hostsMatchPolicy: hosts_ok }
      end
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
