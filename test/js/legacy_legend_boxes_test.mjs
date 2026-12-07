import {test} from "node:test"
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
import vm from "node:vm"

const source = readFileSync(new URL("../../assets/js/legacy_legend_boxes.js", import.meta.url), "utf8")
const width = 200, height = 100

function align(rectangles, positions) {
  const data = new Uint8ClampedArray(width * height * 4).fill(255)
  for (const [left, top, right, bottom] of rectangles) {
    for (let y = top; y <= bottom; y++) {
      for (let x = left; x <= right; x++) {
        if (x === left || x === right || y === top || y === bottom) {
          const i = 4 * (y * width + x)
          data.fill(0, i, i + 3)
        }
      }
    }
  }
  const canvas = {getContext: () => ({drawImage() {}, getImageData: () => ({data})})}
  const image = {complete: true, naturalWidth: width, naturalHeight: height}
  const diagram = {style: {}}
  const markers = positions.map(([x, y]) => ({style: {left: x + "%", top: y + "%"}, hidden: true}))
  const el = {querySelector: selector => selector === "img" ? image : diagram, querySelectorAll: () => markers}
  const context = vm.createContext({document: {createElement: () => canvas}})
  vm.runInContext(source.replace("export const LegacyLegendBoxes", "globalThis.hook"), context)
  context.hook.mounted.call({el})
  return {markers, diagram}
}

test("old labels snap to distinct nearby boxes on the image", () => {
  const {markers, diagram} = align([[95, 10, 175, 22], [15, 70, 65, 90]], [[72, 26], [18, 75]])
  assert.deepEqual(markers.map(marker => [marker.hidden, marker.style.left, marker.style.top]), [
    [false, "67.5%", "16%"], [false, "20%", "80%"]
  ])
  assert.equal(diagram.style.display, "none")
})

test("missing, competing or shared boxes preserve the complete standalone diagram", () => {
  for (const [boxes, positions] of [
    [[[95, 10, 175, 22]], [[72, 24], [18, 75]]],
    [[[95, 10, 175, 22], [95, 28, 175, 40]], [[72, 25]]],
    [[[95, 10, 175, 22]], [[72, 18], [68, 23]]]
  ]) {
    const {markers, diagram} = align(boxes, positions)
    assert.ok(markers.every(marker => marker.hidden))
    assert.equal(diagram.style.display, undefined)
  }
})
