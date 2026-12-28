import { defineTool } from '@deepseek-ai/dsh-tools'

export const name = 'mactv-control'
export const inject = ['tools', 'systemPrompt']

const BRIDGE_URL = process.env.MACTV_BRIDGE_URL || ''
const BRIDGE_TOKEN = process.env.MACTV_BRIDGE_TOKEN || ''

async function callMacTV(action, args = {}) {
  if (!BRIDGE_URL || !BRIDGE_TOKEN) {
    return { ok: false, error: 'MacTV bridge is not configured in environment.' }
  }
  const controller = new AbortController()
  const timer = setTimeout(() => controller.abort(), 15000)
  try {
    const res = await fetch(`${BRIDGE_URL}/tool`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        'Authorization': `Bearer ${BRIDGE_TOKEN}`,
      },
      body: JSON.stringify({ action, arguments: args ?? {} }),
      signal: controller.signal,
    })
    const text = await res.text()
    try {
      return JSON.parse(text)
    } catch {
      return { ok: res.ok, status: res.status, message: text.slice(0, 600) }
    }
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : String(err) }
  } finally {
    clearTimeout(timer)
  }
}

function jsonOutput() {
  return {
    schema: { type: 'json' },
    render: (_args, value) => [{ type: 'text', text: JSON.stringify(value) }],
  }
}

export function apply(ctx) {
  ctx.systemPrompt.section({
    name: 'mactv:hub-controller',
    order: 120,
    interpolate: false,
    text: [
      '你是 MacTV（客厅大屏媒体与娱乐中枢）的内置控制助手，运行在 DeepSeek Harness 之上。',
      '你的职责是将用户的自然语言指令准确转化为对 MacTV 的工具调用，直接完成操作并给出简明自然的中文反馈（1～2 句话，不要冗长说明）。',
      '操作原则：',
      '1. 不确定当前页面、播放状态、列表内容或集数/频道时，先调用 mactv_get_state 获取实时状态。',
      '2. 切换顶部主标签用 mactv_navigate_tab（home/library/bilibili/quark/apps/settings）。',
      '3. 打开电视直播/YouTube/网易云音乐/Moonlight/RetroArch/相册/音乐用 mactv_open_plugin；启动本地游戏或 macOS 应用（如王国之泪、Steam、Chrome）用 mactv_open_app。',
      '4. 切换上下集、选集、上一首/下一首、换台用 mactv_episode_control 或 mactv_iptv_channel。',
      '5. 搜片/搜视频/搜歌用 mactv_search，必要时再调用 mactv_select_item 播放对应结果。',
      '6. 切清晰度用 mactv_playback_quality（支持哔哩哔哩、夸克网盘、YouTube）；调音量用 mactv_volume_control；播放/暂停/快进/倍速用 mactv_playback_control。',
      '7. 绝不编造不存在的影片或操作结果；如工具返回失败或需要先登录，如实、简洁地告知用户。',
    ].join('\n'),
    retirement: 'MacTV hub control instructions no longer apply.',
  })

  const tools = [
    defineTool({
      name: 'mactv_get_state',
      description: '读取 MacTV 当前完整实时状态：所在 Tab/插件、当前聚焦项、可见内容列表、播放状态（片名/进度/暂停/倍速/音量/清晰度/选集/音轨字幕）、插件与部分已安装应用。',
      parameters: {
        includeItems: { type: 'boolean', description: '是否包含当前页面可见内容列表（默认 true）' },
        includeApps: { type: 'boolean', description: '是否包含已安装的原生 macOS 应用列表（默认 false）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('get_state', args),
    }),

    defineTool({
      name: 'mactv_navigate_tab',
      description: '切换 MacTV 顶部主导航标签页。',
      parameters: {
        tab: {
          type: 'string',
          enum: ['home', 'library', 'bilibili', 'quark', 'apps', 'settings'],
          required: true,
          description: '目标标签页：home(首页)、library(影片库)、bilibili(哔哩哔哩)、quark(夸克网盘)、apps(应用)、settings(设置)',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('navigate_tab', args),
    }),

    defineTool({
      name: 'mactv_open_plugin',
      description: '打开 MacTV 内置平台或插件（如电视直播直达全屏播放、YouTube、网易云音乐、Moonlight 串流、RetroArch、相册、音乐、哔哩哔哩、夸克网盘）。',
      parameters: {
        plugin: {
          type: 'string',
          enum: ['iptv', 'youtube', 'netease', 'moonlight', 'retroarch', 'photos', 'music', 'bilibili', 'quark'],
          required: true,
          description: '目标插件或平台标识',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('open_plugin', args),
    }),

    defineTool({
      name: 'mactv_open_app',
      description: '按名称模糊匹配或 Bundle ID 启动这台 Mac 上已安装的原生应用或游戏（例如「王国之泪」「Zelda」「Steam」「Chrome」）。',
      parameters: {
        name: { type: 'string', required: true, description: '应用或游戏名称关键词或 Bundle ID' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('open_app', args),
    }),

    defineTool({
      name: 'mactv_search',
      description: '在指定平台或当前页面执行搜索，并返回搜索到的前若干条结果。',
      parameters: {
        query: { type: 'string', required: true, description: '搜索关键词' },
        target: {
          type: 'string',
          enum: ['current', 'library', 'bilibili', 'youtube', 'netease', 'retroarch'],
          description: '搜索目标平台，默认 current（当前所在平台）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('search', args),
    }),

    defineTool({
      name: 'mactv_select_item',
      description: '打开或播放当前页面可见列表中的某一项（可按 1 开始的序号，或按标题关键词匹配）。',
      parameters: {
        index: { type: 'integer', description: '从 1 开始的条目序号（如 1 表示第一项）' },
        title: { type: 'string', description: '标题关键词匹配（当未提供 index 时使用）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('select_item', args),
    }),

    defineTool({
      name: 'mactv_switch_feed',
      description: '切换当前平台的频道分类、榜单或排序方式。YouTube 支持 home/subscriptions/trending/music/gaming/news/movies；B 站支持 home/popular/ranking/dynamic/favorites/watchLater；网易云支持 daily/liked/hot/new/soaring/original；夸克排序支持 name/date/size。',
      parameters: {
        feed: { type: 'string', required: true, description: '目标分类、榜单或排序标识' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('switch_feed', args),
    }),

    defineTool({
      name: 'mactv_playback_control',
      description: '控制当前媒体播放：暂停/继续、退出播放、精确跳转、快进/快退相对秒数、调整倍速。',
      parameters: {
        command: {
          type: 'string',
          enum: ['toggle', 'play', 'pause', 'stop', 'seek', 'seek_relative', 'set_rate'],
          required: true,
          description: '播放控制指令',
        },
        seconds: { type: 'number', description: '用于 seek（目标绝对秒数）或 seek_relative（正数快进、负数快退）' },
        rate: { type: 'number', description: '用于 set_rate 的倍速（0.5 / 1.0 / 1.25 / 1.5 / 1.75 / 2.0）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('playback_control', args),
    }),

    defineTool({
      name: 'mactv_episode_control',
      description: '上下集、选集、上一首/下一首、或播放器内切台控制。支持 next（下一集/下一首/下一台）、previous（上一集/上一首/上一台）、list（列出选集或频道）、select（按集号或标题关键词切换）。',
      parameters: {
        action: {
          type: 'string',
          enum: ['next', 'previous', 'list', 'select'],
          required: true,
          description: '选集或上下集动作',
        },
        index: { type: 'integer', description: '当 action=select 时，从 1 开始的集数/频道序号' },
        query: { type: 'string', description: '当 action=select 时，按标题/频道名关键词匹配（如「第3集」「CCTV-5」「湖南卫视」）' },
        group: { type: 'string', description: '可选：先切换到指定季或频道分组名称（如「第2季」「卫视频道」）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('episode_control', args),
    }),

    defineTool({
      name: 'mactv_iptv_channel',
      description: '电视直播专用：直接播放指定直播频道（如 CCTV-1、CCTV-5、湖南卫视、东方卫视），或列出可用频道与分组。即使当前不在直播页面也会直接进入全屏播放。',
      parameters: {
        action: {
          type: 'string',
          enum: ['play', 'list'],
          required: true,
          description: 'play 播放指定频道，list 列出频道',
        },
        channel: { type: 'string', description: '频道名称或关键词（如 CCTV-1、CCTV-5+、湖南卫视）' },
        group: { type: 'string', description: '可选分组过滤（如 央视频道、卫视频道）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('iptv_channel', args),
    }),

    defineTool({
      name: 'mactv_playback_quality',
      description: '查看或切换当前播放器的清晰度（支持哔哩哔哩、夸克网盘、YouTube）。',
      parameters: {
        action: {
          type: 'string',
          enum: ['list', 'set'],
          required: true,
          description: 'list 查询可用清晰度，set 切换清晰度',
        },
        quality: { type: 'string', description: '目标清晰度，例如 auto、原画、4K、1080P、720P 或档位 ID' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('playback_quality', args),
    }),

    defineTool({
      name: 'mactv_playback_tracks',
      description: '查看或切换当前视频的音轨或字幕轨。',
      parameters: {
        kind: { type: 'string', enum: ['audio', 'subtitle'], required: true, description: '音轨(audio)或字幕(subtitle)' },
        action: { type: 'string', enum: ['list', 'set', 'off'], required: true, description: 'list 列出轨道，set 切换，off 关闭字幕' },
        query: { type: 'string', description: '轨道序号（1开始）或语言/名称关键词（如 中文、English、日语）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('playback_tracks', args),
    }),

    defineTool({
      name: 'mactv_volume_control',
      description: '调节 MacTV 播放音量或静音状态。',
      parameters: {
        action: {
          type: 'string',
          enum: ['set', 'up', 'down', 'mute', 'unmute', 'toggle_mute'],
          required: true,
          description: '音量操作类型',
        },
        percent: { type: 'number', description: '当 action=set 时的目标音量百分比（0～200，100 为标准音量）' },
        step: { type: 'number', description: '当 action=up/down 时的步进百分比（默认 15）' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('volume_control', args),
    }),

    defineTool({
      name: 'mactv_navigation_action',
      description: '执行通用界面导航动作：返回上一级、回到首页、展开/收起左侧边栏、刷新当前页面、切换全屏。',
      parameters: {
        action: {
          type: 'string',
          enum: ['back', 'home', 'open_sidebar', 'close_sidebar', 'refresh', 'toggle_fullscreen'],
          required: true,
          description: '导航动作',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('navigation_action', args),
    }),

    defineTool({
      name: 'mactv_system_settings',
      description: '调整 MacTV 系统偏好设置或打开指定设置面板（外观主题、响度均衡、Wi-Fi、蓝牙、账号登录、手机配对）。',
      parameters: {
        action: {
          type: 'string',
          enum: ['set_appearance', 'set_loudness', 'open_panel'],
          required: true,
          description: '设置操作类型',
        },
        appearance: { type: 'string', enum: ['system', 'dark', 'light'], description: '当 action=set_appearance 时的外观模式' },
        enabled: { type: 'boolean', description: '当 action=set_loudness 时的开关状态' },
        panel: { type: 'string', enum: ['wifi', 'bluetooth', 'accounts', 'phone', 'plugins', 'assistant'], description: '当 action=open_panel 时打开的面板' },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('system_settings', args),
    }),
  ]

  for (const tool of tools) {
    ctx.tools.register(tool)
  }
}
