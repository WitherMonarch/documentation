import type { Register } from 'claude-code'

// Draws the words of the working line (the spinner text) in a bold moving rainbow while the /larp level
// is 4 and /larp is shown. At any other level the line is left alone.
// Same rainbow as larp/gradient.sh: STEP hue degrees between characters, SPEED hue degrees per second.
const STEP = 18
const SPEED = 45
const TICK_MS = 250

const hex = (hue: number): string => {
  const channel = (n: number): string => {
    const k = (n + hue / 60) % 6
    const v = 1 - Math.max(0, Math.min(k, 4 - k, 1))
    return Math.round(v * 255).toString(16).padStart(2, '0')
  }
  return '#' + channel(5) + channel(3) + channel(1)
}

// One entry per drawn character: an emoji keeps its variation selector (U+FE0F).
const characters = (text: string): string[] =>
  Array.from(text).reduce<string[]>((all, c) => {
    if (c.codePointAt(0) === 0xfe0f && all.length > 0) all[all.length - 1] += c
    else all.push(c)
    return all
  }, [])

export const register: Register = on => {
  let isMax = false
  let now = 0

  on('session.start', async ($, e, next) => {
    const home = await $.env.get('HOME')
    const state = (await $.env.get('XDG_STATE_HOME')) || home + '/.local/state'
    const toggles = state + '/claude-toggles'

    const check = async () => {
      const level = await $.fs.read(toggles + '/swarm').catch(() => '')
      const isOff = await $.fs.exists(toggles + '/larp.off')
      const was = isMax
      isMax = level.startsWith('4') && !isOff
      if (was !== isMax) $.ui.invalidate('ui.render')
    }

    await check()
    $.clock.every(1000, check)
    $.clock.every(TICK_MS, async () => {
      if (!isMax) return
      now = await $.clock.now()
      $.ui.invalidate('ui.render')
    })
    return next(e)
  })

  const hue = (position: number): number =>
    (((position * STEP - ((now / 1000) * SPEED)) % 360) + 360) % 360

  // Keeps the engine's own line and paints over its words alone, so the timer and token count stay live.
  // The line has one blank row above it and its moving glyph in the first two columns.
  on('ui.render', { component: 'Spinner' }, async ($, e, next) => {
    const line = await next(e)
    // A subagent's line names its agent instead and may be laid out differently.
    if (!isMax || e.surface !== 'terminal' || e.requestId !== (await $.session.id())) return line
    const { Box, Text } = $.ui.resolve(e)
    return (
      <Box>
        {line}
        <Box position="absolute" top={1} left={2}>
          <Text wrap="truncate">
            {characters((e.props.message ?? e.props.word) + e.props.suffix).map((c, i) => (
              <Text weight="bold" color={hex(hue(i))}>{c}</Text>
            ))}
          </Text>
        </Box>
      </Box>
    )
  })
}
