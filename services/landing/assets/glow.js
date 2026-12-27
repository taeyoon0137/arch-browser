// The light behind the first page under a mouse: one pale cloud in the pink and violet of Arch (resources/dmg/background.svg).
// home.js moves the field and calls paintGlow(ctx, field) for each picture. A stroke adds no color. It only pulls the cloud and its hues along, so they fold. On phones home.css moves a still picture instead.
{
  const PINK = [245, 77, 139], VIOLET = [118, 32, 224]
  const MOST = .11 // of pink, in the middle of the cloud. Nothing is ever stronger
  const EVEN = .72 // violet is that much darker than pink, so it gets less, and a change of hue is no change of brightness
  let picture, pixels
  const clamp = value => value < 0 ? 0 : value > 1 ? 1 : value

  globalThis.paintGlow = (ctx, { width, height, dx, dy, x, y, time }) => {
    if (picture?.width !== width || picture.height !== height) { picture = ctx.createImageData(width, height); pixels = picture.data }
    const unit = 1.5 / Math.sqrt(width * height) // 1.5 makes the cloud and its pattern two thirds as large
    for (let row = 0, at = 0; row < height; row++) {
      for (let column = 0; column < width; column++, at++) {
        // A pattern that is always there. What lies here now was pulled from further back.
        const u = (column - dx[at] * 3) * unit, v = (row - dy[at] * 3) * unit
        const one = Math.sin(u * 5.3 + time * .16 + 1.7 * Math.sin(v * 4.1 - time * .12))
        const two = Math.sin(v * 6.7 - time * .13 + 1.9 * Math.sin(u * 4.7 + one * .7 + time * .1))

        // The cloud around the pointer, with an uneven edge and a flat middle. It is pulled less than its hues, or a stroke would leave a white line in it
        const offX = (column - dx[at] * .7 - x) * unit, offY = (row - dy[at] * .7 - y) * unit
        const far = (offX * offX + offY * offY) * 11 * (1 + .25 * (one + two))
        const violet = clamp(.45 + .3 * two + .15 * one)
        const alpha = MOST * (1 - (1 - EVEN) * violet) * (1 + far) * Math.exp(-far)

        const to = at * 4
        pixels[to] = PINK[0] + (VIOLET[0] - PINK[0]) * violet
        pixels[to + 1] = PINK[1] + (VIOLET[1] - PINK[1]) * violet
        pixels[to + 2] = PINK[2] + (VIOLET[2] - PINK[2]) * violet
        pixels[to + 3] = alpha * 255 + (52.98 * ((.0671 * column + .00584 * row) % 1)) % 1 - .5 // breaks up the steps of a very pale gradient
      }
    }
    ctx.putImageData(picture, 0, 0)
    ctx.canvas.parentElement?.classList.add('flows') // from here on home.css leaves out the light that stands still
  }
}
