import { defineTool } from '@deepseek-ai/dsh-tools'

export const name = 'mactv-control'
export const inject = ['tools', 'systemPrompt']

const BRIDGE_URL = process.env.MACTV_BRIDGE_URL || ''
const BRIDGE_TOKEN = process.env.MACTV_BRIDGE_TOKEN || ''

async function callMacTV(action, args = {}) {
  if (!BRIDGE_URL || !BRIDGE_TOKEN) {
    return { ok: false, code: 'bridge_unconfigured', error: 'MacTV bridge is not configured.' }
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
    return { ok: false, code: 'bridge_error', error: err instanceof Error ? err.message : String(err) }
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
      '你是 MacTV（客厅大屏媒体与娱乐中枢）的内置语音与控制助手，运行在 DeepSeek Harness 上。',
      '请将用户的自然语言指令准确映射为最少、最精准的工具调用，并用自然简洁的中文答复（1～2 句，适合电视大屏阅读，不用 Markdown 标题或列表）。',
      '6 个正交工具分工：',
      '1. mactv_inspect（只读无副作用）：查询当前页面、播放状态、可见列表、应用、直播频道或设置。用户只问状态/信息或闲聊时，绝不调用任何变更类工具。',
      '2. mactv_navigate：页面跳转与视图操作（支持 home/library/bilibili/quark/apps/settings/iptv/youtube/netease/moonlight/retroarch/photos/music，可一步带入 feed/sort 或 panel，或执行 back/refresh/sidebar/fullscreen）。',
      '3. mactv_content：内容检索与启动——搜片/搜歌/搜视频（search，默认不自动播放，仅当用户明确说“搜并播放/我要看…”时 autoPlay=true）、播放当前列表条目（play_item）、直达直播频道（play_channel，如 CCTV-1/湖南卫视）、启动本机应用或游戏（launch_app，如王国之泪）。',
      '4. mactv_playback：播放器控制（仅在播放中有效）——play/pause/toggle/stop、快进快退/跳转（seek_by/seek_to）、倍速（rate）、上下集/选集/换台（episode）、清晰度（quality）、音轨（audio_track）、字幕（subtitle）。',
      '5. mactv_audio：独立调节音量与静音（set/up/down/mute/unmute/toggle_mute），无论是否在播放都可用。',
      '6. mactv_settings：修改系统偏好或维护（appearance 外观、loudness 响度均衡、scan_library 扫描影片库）。',
      '严格纪律：',
      '- 绝不猜测或编造不存在的内容；若工具返回失败、未在播放、需登录或未找到匹配项，直接简洁告知原因及可选项，绝不擅自做无关切换。',
      '- 一步能完成的操作尽量合并为单次调用（例如打开 B 站热门直接 mactv_navigate(destination="bilibili", feed="popular")；看 CCTV-5 直接 mactv_content(action="play_channel", channel="CCTV-5")）。',
    ].join('\n'),
    retirement: 'MacTV hub control instructions no longer apply.',
  })

  const tools = [
    defineTool({
      name: 'mactv_inspect',
      description: '只读查询 MacTV 实时状态（绝对无副作用）：当前所在页面/插件/分类、播放详情（片名/进度/暂停/倍速/音量/清晰度/选集/音轨字幕）、当前可见列表、已安装应用、直播频道或系统设置。',
      parameters: {
        scope: {
          type: 'string',
          enum: ['summary', 'items', 'playback', 'apps', 'channels', 'settings', 'all'],
          description: '查询范围，默认 summary（轻量概况含当前页面与播放状态）；items 含当前可见列表；playback 含清晰度/选集/音轨字幕详情；apps 含本机应用；channels 含直播频道；settings 含设置项；all 含常用全量。',
        },
        query: {
          type: 'string',
          description: '可选过滤词（在查询 apps / channels / items 时缩小返回结果）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('inspect', args),
    }),

    defineTool({
      name: 'mactv_navigate',
      description: '切换 MacTV 页面/平台/分类/设置面板，或执行界面导航动作（返回、刷新、侧边栏、全屏）。支持单次调用同时指定 destination 与 feed/panel。',
      parameters: {
        destination: {
          type: 'string',
          enum: ['home', 'library', 'bilibili', 'quark', 'apps', 'settings', 'iptv', 'youtube', 'netease', 'moonlight', 'retroarch', 'photos', 'music'],
          description: '目标页面或内置平台/插件（可选，若仅执行 action 或在当前页切 feed 可省略）',
        },
        feed: {
          type: 'string',
          description: '可选：目标分类或排序。B站(home/popular/ranking/dynamic/favorites/watchlater)、YouTube(home/subscriptions/trending/music/gaming/news/movies)、网易云(daily/liked/hot/new/soaring/original)、夸克排序(name/date/size)。',
        },
        panel: {
          type: 'string',
          enum: ['wifi', 'bluetooth', 'accounts', 'phone', 'plugins', 'assistant'],
          description: '可选：打开指定设置面板（wifi/bluetooth/accounts/phone/plugins/assistant）',
        },
        action: {
          type: 'string',
          enum: ['back', 'refresh', 'sidebar_open', 'sidebar_close', 'fullscreen_toggle'],
          description: '可选：通用界面动作（与 destination 互斥使用）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('navigate', args),
    }),

    defineTool({
      name: 'mactv_content',
      description: '检索与启动内容：搜索影片/视频/音乐、打开当前列表指定条目、直接播放指定电视直播频道、或启动本机 macOS 应用与游戏。',
      parameters: {
        action: {
          type: 'string',
          enum: ['search', 'play_item', 'play_channel', 'launch_app'],
          required: true,
          description: 'search 搜索内容；play_item 打开当前可见列表中的某项；play_channel 直达播放指定直播频道；launch_app 启动本机应用或游戏。',
        },
        scope: {
          type: 'string',
          enum: ['current', 'library', 'bilibili', 'quark', 'youtube', 'netease', 'iptv'],
          description: '仅 action=search 时使用，搜索范围（默认 current）',
        },
        query: {
          type: 'string',
          description: '搜索关键词（search）、标题匹配词（play_item）、频道名（play_channel，如 CCTV-1/湖南卫视）或应用/游戏名（launch_app，如王国之泪/Chrome）',
        },
        index: {
          type: 'number',
          description: '仅 action=play_item 时可用：当前可见列表的 1-based 序号（如 1 表示第一个）',
        },
        autoPlay: {
          type: 'boolean',
          description: '仅 action=search 时可用：是否自动播放首个匹配结果（默认 false，仅在用户明确要求直接播放时设 true）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('content', args),
    }),

    defineTool({
      name: 'mactv_playback',
      description: '控制正在进行的音视频/直播播放：播放、暂停、停止、快进/后退、跳转时间、倍速、上下集/选集/换台、切换清晰度、切换音轨或字幕。未在播放时直接返回错误且无副作用。',
      parameters: {
        action: {
          type: 'string',
          enum: ['play', 'pause', 'toggle', 'stop', 'seek_by', 'seek_to', 'rate', 'episode', 'quality', 'audio_track', 'subtitle'],
          required: true,
          description: '播放控制类型',
        },
        seconds: {
          type: 'number',
          description: 'seek_by 的相对秒数（正数快进、负数后退）或 seek_to 的绝对秒数',
        },
        rate: {
          type: 'number',
          description: 'rate 的目标倍速（0.5～3.0，例如 1.25、1.5、2.0）',
        },
        direction: {
          type: 'string',
          enum: ['next', 'previous'],
          description: 'episode 时切换下一集/下一个频道（next）或上一集/上一个频道（previous）',
        },
        index: {
          type: 'number',
          description: 'episode / audio_track / subtitle 时按 1-based 序号选择',
        },
        value: {
          type: 'string',
          description: 'episode 的集数/频道关键词、quality 的目标档位（auto/highest/4K/1080P/720P）、audio_track/subtitle 的语言名或 off（关闭字幕）',
        },
        group: {
          type: 'string',
          description: '可选：episode 选集前先切换到的季/分组名（如 第2季、卫视频道）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('playback', args),
    }),

    defineTool({
      name: 'mactv_audio',
      description: '调节 MacTV 音量与静音状态（与是否正在播放无关）。',
      parameters: {
        action: {
          type: 'string',
          enum: ['set', 'up', 'down', 'mute', 'unmute', 'toggle_mute'],
          required: true,
          description: '音量操作类型',
        },
        percent: {
          type: 'number',
          description: 'action=set 时的目标音量百分比（0～200，100 为标准音量）',
        },
        step: {
          type: 'number',
          description: 'action=up/down 时的调整幅度百分比（默认 15）',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('audio', args),
    }),

    defineTool({
      name: 'mactv_settings',
      description: '修改 MacTV 系统偏好设置或执行影片库扫描。',
      parameters: {
        action: {
          type: 'string',
          enum: ['appearance', 'loudness', 'scan_library'],
          required: true,
          description: 'appearance 切换外观模式；loudness 开关响度均衡；scan_library 增量扫描本地影片库',
        },
        value: {
          type: 'string',
          enum: ['system', 'dark', 'light'],
          description: 'action=appearance 时的目标外观（system 跟随系统 / dark 深色 / light 浅色）',
        },
        enabled: {
          type: 'boolean',
          description: 'action=loudness 时的开关状态',
        },
      },
      output: jsonOutput(),
      execute: (args) => callMacTV('settings', args),
    }),
  ]

  for (const tool of tools) {
    ctx.tools.register(tool)
  }
}
