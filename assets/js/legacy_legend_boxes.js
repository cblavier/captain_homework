// Older questions have positions on a separate diagram. Only move their numbers
// when the illustration itself contains a matching set of closed answer boxes.
function locateBox(pixels, width, height, marker) {
  const x = Math.round(parseFloat(marker.style.left) * (width - 1) / 100)
  const y = parseFloat(marker.style.top) * (height - 1) / 100
  const dark = (column, row) => {
    const i = 4 * (row * width + column)
    return pixels[i + 3] > 160 && Math.max(pixels[i], pixels[i + 1], pixels[i + 2]) < 190
  }
  const lines = []
  const tolerance = 3

  for (let row = Math.max(0, Math.floor(y - height * .20)); row <= Math.min(height - 1, y + height * .20); row++) {
    if (!dark(x, row)) continue
    let left = x, right = x
    while (left > 0 && dark(left - 1, row)) left--
    while (right < width - 1 && dark(right + 1, row)) right++
    if (right - left < width * .06) continue
    const previous = lines.at(-1)
    if (previous && previous.lastRow === row - 1 &&
        Math.abs(previous.left - left) <= tolerance && Math.abs(previous.right - right) <= tolerance) {
      previous.lastRow = row
    } else {
      lines.push({left, right, row, lastRow: row})
    }
  }

  const boxes = []
  for (const top of lines) {
    for (const bottom of lines) {
      const h = bottom.row - top.row
      if (h < 5 || h > height * .25 || Math.abs(top.left - bottom.left) > tolerance ||
          Math.abs(top.right - bottom.right) > tolerance) continue

      const centerY = (top.row + bottom.row) / 2
      if (Math.abs(centerY - y) > height * .12) continue
      const closed = [top.left, top.right].every(edge => {
        let hits = 0
        for (let row = top.row + 1; row < bottom.row; row++) {
          if ([-1, 0, 1].some(dx => edge + dx >= 0 && edge + dx < width && dark(edge + dx, row))) hits++
        }
        return hits >= .8 * (h - 1)
      })
      if (closed && !boxes.some(box => Math.abs(box.y - centerY) < tolerance)) {
        boxes.push({x: (top.left + top.right) / 2, y: centerY})
      }
    }
  }

  boxes.sort((a, b) => Math.abs(a.y - y) - Math.abs(b.y - y))
  if (boxes.length > 1 && Math.abs(boxes[1].y - y) - Math.abs(boxes[0].y - y) < height * .025) return null
  return boxes[0]
}

function alignLegacyLabels(container, image) {
  if (!image.naturalWidth || !image.naturalHeight) return
  const canvas = document.createElement("canvas")
  const scale = Math.min(1, 1000 / Math.max(image.naturalWidth, image.naturalHeight))
  canvas.width = Math.max(1, Math.round(image.naturalWidth * scale))
  canvas.height = Math.max(1, Math.round(image.naturalHeight * scale))
  const context = canvas.getContext("2d")
  if (!context) return
  context.drawImage(image, 0, 0, canvas.width, canvas.height)
  let pixels
  try {
    pixels = context.getImageData(0, 0, canvas.width, canvas.height).data
  } catch {
    return
  }
  const markers = Array.from(container.querySelectorAll(".legend-marker"))
  const boxes = markers.map(marker => locateBox(pixels, canvas.width, canvas.height, marker))
  if (boxes.some(box => !box) || new Set(boxes.map(box => [box.x, box.y].join(","))).size !== boxes.length) return

  for (const [index, box] of boxes.entries()) {
    const marker = markers[index]
    marker.style.left = (100 * box.x / canvas.width) + "%"
    marker.style.top = (100 * box.y / canvas.height) + "%"
    marker.hidden = false
  }
  container.querySelector(".diagram").style.display = "none"
}

export const LegacyLegendBoxes = {
  mounted() {
    this.image = this.el.querySelector("img")
    this.align = () => alignLegacyLabels(this.el, this.image)
    if (this.image.complete) this.align()
    else this.image.addEventListener("load", this.align, {once: true})
  },
  destroyed() {
    this.image.removeEventListener("load", this.align)
  }
}
