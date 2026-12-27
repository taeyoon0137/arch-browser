// The canvas stays in the shell when the guide replaces main.
{
  const canvas = document.querySelector('body > .glow > canvas')
  const ctx = canvas?.getContext('2d')
  if (ctx && typeof paintGlow === 'function') {
    const mobile = matchMedia('(pointer: coarse), (hover: none)')
    const motion = matchMedia('(prefers-reduced-motion: reduce)')
    const step = 1000 / 60
    const clamp = (n, limit) => Math.max(-limit, Math.min(limit, n))
    let field, velocity, next, targetX, targetY, sample
    let visible = false, frame = null, last = 0, remainder = 0

    // Lay down the whole stroke, including the distance between sparse events.
    // A moving ridge and its two troughs disturb the surface without lifting it as a whole.
    function stroke(x, y, now) {
      const { width, height, dx, dy, wave } = field
      const fromX = sample == null ? x : targetX, fromY = sample == null ? y : targetY
      const distance = Math.hypot(x - fromX, y - fromY)
      const speed = sample == null ? 0 : Math.min(1, distance / Math.max(1, now - sample) * 5)
      const count = Math.max(1, Math.ceil(distance / 2))
      const push = (0.25 + speed * 1.8) / count
      const lift = sample == null ? 0.6 : (0.025 + speed * 0.14) * distance / count
      const radius = 7 + speed * 6
      for (let n = 1; n <= count; n++) {
        const cx = fromX + (x - fromX) * n / count, cy = fromY + (y - fromY) * n / count
        for (let row = Math.max(0, Math.ceil(cy - radius)); row <= Math.min(height - 1, cy + radius); row++) {
          for (let col = Math.max(0, Math.ceil(cx - radius)); col <= Math.min(width - 1, cx + radius); col++) {
            const r = ((col - cx) ** 2 + (row - cy) ** 2) / (radius * radius)
            if (r >= 1) continue
            const i = row * width + col, weight = (1 - r) ** 3
            dx[i] = clamp(dx[i] + (x - fromX) * push * weight, 15)
            dy[i] = clamp(dy[i] + (y - fromY) * push * weight, 15)
            wave[i] = clamp(wave[i] + lift * weight * (1 - 5 * r), 1)
          }
        }
      }
      targetX = x
      targetY = y
      sample = now
      field.energy = Math.max(field.energy, 0.25 + 0.75 * speed)
    }

    // Fixed 60 Hz steps. Read the old surface throughout a step, then swap the buffers.
    function advance() {
      const { width, height, dx, dy, wave } = field
      for (let row = 0; row < height; row++) {
        for (let col = 0; col < width; col++) {
          const i = row * width + col, h = wave[i]
          const left = col ? wave[i - 1] : h, right = col + 1 < width ? wave[i + 1] : h
          const up = row ? wave[i - width] : h, down = row + 1 < height ? wave[i + width] : h
          velocity[i] = 0.93 * velocity[i] + 0.39 * (left + right + up + down - 4 * h) - 0.006 * h
          next[i] = clamp(h + velocity[i], 1)
          dx[i] = clamp(dx[i] * 0.95 + (left - right) * 1.6, 15)
          dy[i] = clamp(dy[i] * 0.95 + (up - down) * 1.6, 15)
        }
      }
      field.wave = next
      next = wave
      field.time += 1 / 60
      field.energy *= 0.95
      field.x += (targetX - field.x) * 0.42
      field.y += (targetY - field.y) * 0.42
    }

    function tick(now) {
      frame = null
      remainder += Math.max(0, Math.min(50, now - last))
      last = now
      while (remainder >= step - 0.1) {
        advance()
        remainder -= step
      }
      if (field.energy < 0.001) {
        field.energy = 0
        field.x = targetX
        field.y = targetY
        for (const buffer of [field.dx, field.dy, field.wave, velocity]) buffer.fill(0)
      } else frame = requestAnimationFrame(tick)
      paintGlow(ctx, field)
    }

    function wake() {
      if (frame !== null) return
      last = performance.now()
      remainder = 0
      frame = requestAnimationFrame(tick)
    }

    function sync() {
      const home = document.querySelector('body > main.home > .layers')
      const shown = home && visible && !document.hidden && !document.documentElement.classList.contains('telling')
      // Touch screens use only the drifting background in home.css.
      const animate = shown && !mobile.matches && !reduced()
      const scale = 200 / Math.max(innerWidth, innerHeight, 1)
      const width = Math.max(1, Math.round(innerWidth * scale)), height = Math.max(1, Math.round(innerHeight * scale))
      if (animate && field?.width === width && field.height === height) return
      cancelAnimationFrame(frame)
      frame = sample = null
      if (!animate) {
        field = velocity = next = null
        canvas.parentElement.classList.remove('flows')
        return
      }
      canvas.width = width
      canvas.height = height
      const buffer = () => new Float32Array(width * height)
      velocity = buffer()
      next = buffer()
      targetX = width * 0.5
      targetY = height * 0.38
      field = { width, height, dx: buffer(), dy: buffer(), wave: buffer(), x: targetX, y: targetY, time: 0, energy: 0 }
      paintGlow(ctx, field)
    }

    addEventListener('pointermove', event => {
      if (!field || event.pointerType !== 'mouse') return
      stroke(event.clientX * field.width / innerWidth, event.clientY * field.height / innerHeight, event.timeStamp)
      wake()
    }, { passive: true })
    document.documentElement.addEventListener('pointerleave', () => { sample = null })
    addEventListener('resize', sync)
    document.addEventListener('visibilitychange', sync)
    mobile.addEventListener('change', sync)
    motion.addEventListener('change', sync)
    const observer = new MutationObserver(sync)
    observer.observe(document.body, { childList: true })
    observer.observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'data-design-motion'] })
    new IntersectionObserver(entries => { visible = entries.at(-1).isIntersecting; sync() }).observe(canvas)
  }
}
