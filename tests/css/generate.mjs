// Writes the generated fixtures of the CSS test to build/css/generated:
//   matrix-*   every property at every kind of value, in every kind of parent, on every kind of
//              element, as an element, and as a component styled where it is placed and in its root;
//   fuzz       random combinations of them, the same ones every run;
//   placed-*   the handmade fixtures with their elements turned into components.
// A generated fixture is a sheet of cells, <div data-name="c12">, each a case of its own that the
// test judges alone; manifest.json says what each one is. Add a value to a table below, and it is
// tested everywhere.
//
//	node tests/css/generate.mjs [-seeds=n]
import fs from 'node:fs'
import path from 'node:path'

const here = path.dirname(new URL(import.meta.url).pathname)
const out = path.resolve(here, '../../build/css/generated')
const seeds = Number(process.argv.find((a) => a.startsWith('-seeds='))?.slice(7) ?? 2400)
// Sheets of fixtures that are gone would still be drawn.
fs.rmSync(out, { recursive: true, force: true })

// --- What a cell holds.

const CELL_W = 130
const CELL_H = 100
const COLUMNS = 8
const ROWS = 5

// Parents of the element under test, by name. Percentages, stretching, shrinking and the static
// position all depend on them.
const PARENTS = {
  block: 'width: 110px; height: 80px',
  'block-auto': 'width: 110px',
  'block-hug': 'width: fit-content; position: absolute; left: 0; top: 0',
  row: 'display: flex; width: 110px; height: 80px',
  'row-auto': 'display: flex; width: 110px',
  'row-center': 'display: flex; align-items: center; justify-content: center; width: 110px; height: 80px',
  'row-hug': 'display: flex; width: fit-content; position: absolute; left: 0; top: 0',
  'row-wrap': 'display: flex; flex-wrap: wrap; width: 90px; height: 80px',
  column: 'display: flex; flex-direction: column; width: 110px; height: 80px',
  'column-auto': 'display: flex; flex-direction: column; width: 110px',
  'column-start': 'display: flex; flex-direction: column; align-items: flex-start; width: 110px; height: 80px',
  'column-tight': 'display: flex; flex-direction: column; width: 110px; height: 30px',
  'row-tight': 'display: flex; width: 50px; height: 80px',
  grid: 'display: grid; grid-template-columns: 1fr 1fr; grid-template-rows: 36px 36px; width: 110px; height: 80px',
  'grid-auto': 'display: grid; grid-template-columns: 50px auto; width: 110px',
  'grid-center': 'display: grid; place-items: center; width: 110px; height: 80px',
  padded: 'position: relative; width: 110px; height: 80px; padding: 6px 10px; border: 2px solid #64748b',
}
const FEW_PARENTS = ['block', 'row', 'column', 'grid', 'row-hug']

const DOT = '<div style="width: 16px; height: 10px; background: #f59e0b"></div>'
const WORDS = 'Some words here'
const PHOTO = '/assets/photo.png'

// The elements under test, by name: their tag, own style and content.
const SUBJECTS = {
  empty: { tag: 'div', style: 'background: #3b82f6', content: '' },
  box: { tag: 'div', style: 'background: #3b82f6', content: DOT },
  flex: { tag: 'div', style: 'display: flex; background: #3b82f6', content: DOT + DOT.replace('f59e0b', 'ef4444') },
  text: { tag: 'p', style: 'font-size: 12px; background: #bfdbfe', content: WORDS },
  words: { tag: 'div', style: 'font-size: 12px; background: #bfdbfe', content: WORDS },
  image: { tag: 'img', style: '', attrs: ` src="${PHOTO}"`, void: true },
  svg: {
    tag: 'svg',
    style: '',
    attrs: ' viewBox="0 0 24 24" width="24" height="24"',
    content: '<circle cx="12" cy="12" r="10" fill="#10b981"/>',
  },
  button: { tag: 'button', style: 'font-family: Inter; background: #bfdbfe; font-size: 12px', content: 'Go' },
}

const LENGTHS = ['0', '30px', '12.5px', '50%', '2em', '1.5rem', 'calc(50% - 10px)', 'calc(10px + 1em)']
const SIZES = [
  ...LENGTHS,
  '150%',
  '200px',
  'auto',
  'fit-content',
  'min-content',
  'max-content',
  'min(60%, 40px)',
  'max(20%, 30px)',
  'clamp(10px, 50%, 40px)',
  '10vw',
  '3ch',
  'fit-content(40px)',
  'stretch',
]
const MARGINS = ['0', '8px', '-8px', '10%', '-10%', 'auto', '1em', 'calc(10% + 2px)']
const INSETS = ['0', '8px', '-8px', '25%', '-10%', '1em', 'calc(50% - 5px)', 'auto']
const ALIGNS = [
  'auto',
  'normal',
  'stretch',
  'start',
  'end',
  'center',
  'flex-start',
  'flex-end',
  'self-start',
  'self-end',
  'baseline',
  'last baseline',
  'safe center',
  'unsafe end',
]
const DISTRIBUTES = [
  'normal',
  'start',
  'end',
  'center',
  'flex-start',
  'flex-end',
  'left',
  'right',
  'stretch',
  'space-between',
  'space-around',
  'space-evenly',
  'safe center',
]
const COLORS = [
  'red',
  'transparent',
  '#0f0',
  '#0f08',
  '#336699',
  '#33669980',
  'rgb(200, 30, 60)',
  'rgba(200, 30, 60, 0.5)',
  'rgb(200 30 60 / 40%)',
  'hsl(200, 80%, 40%)',
  'hsla(200, 80%, 40%, 0.5)',
  'hsl(0.5turn 80% 40%)',
  'hwb(200 20% 20%)',
  'lab(50% 40 59)',
  'lch(50% 70 40)',
  'oklch(0.6 0.2 250)',
  'oklch(60% 0.2 250 / 0.5)',
  'oklab(0.6 0.1 -0.1)',
  'color-mix(in srgb, red 40%, blue)',
  'color-mix(in oklch, red, blue)',
  'color(display-p3 1 0 0)',
  'currentColor',
  'rebeccapurple',
]
const LINE_STYLES = ['none', 'hidden', 'solid', 'dashed', 'dotted', 'double', 'groove', 'ridge', 'inset', 'outset']
const IMAGES = [
  `url(${PHOTO})`,
  'linear-gradient(red, blue)',
  'linear-gradient(45deg, red, lime 30%, blue)',
  'linear-gradient(to right, red 20%, blue 20%)',
  'linear-gradient(to top left, red, transparent)',
  'linear-gradient(0.25turn, red, 60%, blue)',
  'linear-gradient(in oklch, red, blue)',
  'linear-gradient(in hsl longer hue, red, blue)',
  'repeating-linear-gradient(45deg, red 0 5px, blue 5px 10px)',
  'radial-gradient(red, blue)',
  'radial-gradient(circle, red, blue)',
  'radial-gradient(circle at 20% 80%, red, blue 60%)',
  'radial-gradient(closest-side, red, blue)',
  'radial-gradient(circle 15px at left top, red 50%, blue)',
  'radial-gradient(20px 10px at center, red, blue)',
  'radial-gradient(farthest-side at 10px 10px, red, blue)',
  'repeating-radial-gradient(circle, red 0 4px, blue 4px 8px)',
  'conic-gradient(red, blue)',
  'conic-gradient(from 45deg at 30% 30%, red, lime, blue)',
  'conic-gradient(red 25%, blue 0 50%, lime 0)',
  'repeating-conic-gradient(red 0 10%, blue 0 20%)',
  `linear-gradient(rgba(255, 0, 0, 0.5), transparent), url(${PHOTO})`,
]
const POSITIONS = [
  'left top',
  'center',
  'right bottom',
  'top',
  '25% 75%',
  '10px 5px',
  '-5px -5px',
  'right 5px bottom 3px',
  'left 10% top 20%',
  'calc(100% - 5px) 0',
]
const REPEATS = ['repeat', 'no-repeat', 'repeat-x', 'repeat-y', 'round', 'space', 'round space']
const SHAPES = [
  'circle(40%)',
  'circle(15px at 20px 20px)',
  'circle(closest-side at 30% 50%)',
  'ellipse(40% 30%)',
  'ellipse(20px 10px at right bottom)',
  'inset(5px)',
  'inset(10% 20% 5px 0 round 8px)',
  'polygon(50% 0, 100% 100%, 0 100%)',
  'polygon(evenodd, 0 0, 100% 0, 100% 100%, 0 100%, 25% 25%, 75% 25%, 50% 75%)',
  "path('M0 0 L40 0 L20 30 Z')",
  'xywh(5px 5px 50% 50%)',
  'rect(5px 30px 20px 5px)',
  'none',
]
const FILTERS = [
  'blur(2px)',
  'brightness(0.5)',
  'brightness(150%)',
  'contrast(2)',
  'grayscale(1)',
  'grayscale(50%)',
  'hue-rotate(90deg)',
  'invert(1)',
  'opacity(0.4)',
  'saturate(3)',
  'sepia(0.8)',
  'drop-shadow(3px 3px 2px rgba(0, 0, 0, 0.6))',
  'drop-shadow(4px 0 red)',
  'blur(1px) grayscale(1)',
  'none',
]
const TRANSFORMS = [
  'none',
  'translate(10px, 5px)',
  'translate(50%, -25%)',
  'translateX(10px)',
  'translateY(-50%)',
  'rotate(20deg)',
  'rotate(-0.1turn)',
  'scale(1.3)',
  'scale(0.5, 1.2)',
  'scaleX(-1)',
  'scaleY(-1)',
  'skew(15deg)',
  'skew(10deg, 5deg)',
  'skewY(-10deg)',
  'matrix(1, 0.2, -0.2, 1, 5, 5)',
  'translateX(10px) rotate(30deg) scale(0.8)',
  'rotate(30deg) translateX(10px)',
  'perspective(100px) rotateY(40deg)',
  'perspective(100px) rotateX(40deg)',
  'translate3d(5px, 5px, 0)',
  'rotate3d(1, 1, 0, 40deg)',
  'perspective(100px) translateZ(20px)',
  'scale(0)',
]
const BLENDS = [
  'normal',
  'multiply',
  'screen',
  'overlay',
  'darken',
  'lighten',
  'color-dodge',
  'color-burn',
  'hard-light',
  'soft-light',
  'difference',
  'exclusion',
  'hue',
  'saturation',
  'color',
  'luminosity',
  'plus-lighter',
]

// --- The matrix. Each table: with, declarations every case needs beside its own; props, values by
// property; parents and subjects, the names it is drawn in; kids, contents to try inside a box.

const KIDS = {
  dots: DOT + DOT.replace('f59e0b', 'ef4444') + DOT.replace('f59e0b', '8b5cf6'),
  uneven:
    '<div style="width: 14px; height: 24px; background: #f59e0b"></div><div style="width: 30px; height: 8px; background: #ef4444"></div><p style="font-size: 12px">Ab</p>',
  over: '<div style="width: 70px; height: 30px; background: #f59e0b"></div><div style="width: 60px; height: 45px; background: #ef4444"></div>',
  grow: '<div style="flex: 1; min-height: 6px; background: #f59e0b"></div><div style="flex: 2; min-height: 8px; background: #ef4444"></div>',
}
const cross = (props, values) => Object.fromEntries(props.map((p) => [p, values]))
const sides = (prefix, suffix = '') => ['top', 'right', 'bottom', 'left'].map((s) => `${prefix}${s}${suffix}`)
const ALL = Object.keys(PARENTS)

const TABLES = {
  size: {
    props: cross(['width', 'height'], SIZES),
    parents: ALL,
    subjects: ['box', 'text', 'image', 'svg'],
  },
  limits: {
    props: {
      ...cross(
        ['min-width', 'max-width', 'min-height', 'max-height'],
        [
          '0',
          '40px',
          '20px',
          '60%',
          '10%',
          'auto',
          'none',
          'fit-content',
          'min-content',
          'max-content',
          'calc(50% + 5px)',
        ],
      ),
    },
    parents: ALL,
    subjects: ['box', 'text', 'image'],
  },
  ratio: {
    props: { 'aspect-ratio': ['1', '16 / 9', '1 / 2', 'auto', 'auto 2 / 1', '0.5'] },
    withs: [
      '',
      'width: 30px',
      'height: 30px',
      'width: 30px; height: 20px',
      'width: 50%',
      'height: 50%',
      'min-height: 40px',
      'width: 40px; max-height: 15px',
      'width: 30px; padding: 5px; box-sizing: content-box',
    ],
    parents: ALL,
    subjects: ['empty', 'box', 'image'],
  },
  flex: {
    props: {
      flex: [
        '1',
        '2',
        'none',
        'auto',
        'initial',
        '0 0 40px',
        '1 1 0',
        '1 1 50%',
        '0 1 auto',
        '1 0 20px',
        '0.5',
        '1 1 min-content',
      ],
      'flex-grow': ['0', '1', '0.4', '3'],
      'flex-shrink': ['0', '1', '3', '0.5'],
      'flex-basis': ['0', '40px', '50%', 'auto', 'content', 'max-content', 'calc(20% + 5px)', '100px'],
    },
    withs: ['', 'width: 60px', 'height: 50px'],
    parents: [
      'row',
      'row-auto',
      'row-hug',
      'row-wrap',
      'row-tight',
      'column',
      'column-auto',
      'column-tight',
      'block',
      'grid',
    ],
    subjects: ['box', 'text', 'image'],
  },
  margin: {
    props: {
      ...cross(sides('margin-'), MARGINS),
      margin: ['auto', '0 auto', '4px 8px', '10% 5px 2px', '1px 2px 3px 4px'],
      'margin-inline': ['auto', '5px 10px'],
      'margin-block': ['5px 10px'],
      'margin-inline-start': ['7px'],
      'margin-block-end': ['7px'],
    },
    with: 'width: 30px; height: 20px',
    parents: ALL,
    subjects: ['box', 'text'],
  },
  padding: {
    props: {
      ...cross(sides('padding-'), ['0', '8px', '10%', '1em', 'calc(10% + 2px)']),
      padding: ['4px', '4px 8px', '10% 5px 2px', '1px 2px 3px 4px'],
      'padding-inline': ['5px 10px'],
      'padding-block': ['5px'],
      'padding-inline-end': ['7px'],
      'padding-block-start': ['7px'],
    },
    withs: ['', 'width: 40px; height: 30px', 'width: 40px; height: 30px; box-sizing: content-box'],
    parents: ALL,
    subjects: ['box', 'text', 'image', 'button'],
  },
  align: {
    props: { 'align-self': ALIGNS, 'justify-self': ALIGNS, 'place-self': ['center', 'end start', 'stretch'] },
    withs: ['', 'width: 30px; height: 20px'],
    parents: ALL,
    subjects: ['box', 'text', 'image'],
  },
  position: {
    props: {
      ...cross(['left', 'top', 'right', 'bottom'], INSETS),
      inset: ['0', '5px', '10% 20%', 'auto 0 0 auto', '5px auto auto 5px'],
      'inset-inline': ['5px'],
      'inset-block': ['5px'],
      'inset-inline-start': ['9px'],
      'inset-block-end': ['9px'],
    },
    withs: [
      'position: absolute',
      'position: absolute; width: 30px; height: 20px',
      'position: relative; width: 30px; height: 20px',
      'position: sticky; width: 30px; height: 20px',
      'position: absolute; width: 30px; height: 20px; margin: auto',
      'position: absolute; left: 10px; top: 10px',
      'width: 30px; height: 20px',
    ],
    parents: ['block', 'padded', 'row', 'row-center', 'column', 'grid', 'grid-center'],
    subjects: ['box', 'text', 'image'],
  },
  // Fixed elements leave their cell for the frame, so each has a frame of its own.
  fixed: {
    alone: true,
    props: { ...cross(['left', 'top', 'right', 'bottom'], INSETS), inset: ['0', '5px', '10% 20%', 'auto 0 0 auto'] },
    withs: ['position: fixed; width: 30px; height: 20px', 'position: fixed'],
    parents: ['block', 'padded', 'row-center', 'grid'],
    subjects: ['box'],
  },
  stacking: {
    props: { 'z-index': ['auto', '0', '1', '-1', '10'], isolation: ['auto', 'isolate'], order: ['0', '-1', '1', '5'] },
    withs: ['position: relative; width: 40px; height: 30px; margin: -5px', 'width: 40px; height: 30px; margin: -5px'],
    parents: ['block', 'row', 'column', 'grid', 'padded'],
    subjects: ['box', 'image'],
  },
  'grid-item': {
    props: {
      'grid-column': ['1', '2', 'span 2', '1 / 3', '1 / -1', '-1', 'auto', 'auto / span 2', '3', '2 / span 2'],
      'grid-row': ['1', '2', 'span 2', '1 / 3', '1 / -1', '3'],
      'grid-area': ['2 / 1', '1 / 2 / 3 / 3', 'auto'],
      'grid-column-start': ['2', 'span 2'],
      'grid-column-end': ['3', '-1'],
      'grid-row-start': ['2'],
      'grid-row-end': ['3', 'span 2'],
    },
    withs: ['', 'width: 20px; height: 15px', 'width: 50%; height: 50%'],
    parents: ['grid', 'grid-auto', 'grid-center'],
    subjects: ['box', 'text', 'image'],
  },
  display: {
    props: {
      display: [
        'block',
        'inline',
        'inline-block',
        'flex',
        'inline-flex',
        'grid',
        'inline-grid',
        'flow-root',
        'contents',
        'none',
        'list-item',
        'table',
        'inline-table',
        'table-cell',
      ],
    },
    withs: ['', 'width: 40px; height: 30px', 'padding: 5px'],
    parents: ALL,
    subjects: ['box', 'text', 'words', 'image', 'svg', 'button'],
  },
  'flex-box': {
    props: {
      'flex-direction': ['row', 'column', 'row-reverse', 'column-reverse'],
      'flex-wrap': ['nowrap', 'wrap', 'wrap-reverse'],
      'flex-flow': ['column wrap', 'row wrap'],
      'justify-content': DISTRIBUTES,
      'align-items': ALIGNS.slice(1),
      'align-content': DISTRIBUTES,
      'place-content': ['center', 'end space-between'],
      gap: ['0', '5px', '5px 10px', '10%', '1em'],
      'row-gap': ['5px'],
      'column-gap': ['5px', '10%'],
    },
    withs: [
      'display: flex; width: 90px; height: 60px',
      'display: flex; flex-direction: column; width: 90px; height: 60px',
      'display: flex; flex-wrap: wrap; width: 60px; height: 70px',
      'display: flex; flex-direction: column; flex-wrap: wrap; width: 90px; height: 40px',
      'display: flex',
      'display: flex; flex-direction: column',
      'display: inline-flex; padding: 3px 6px',
    ],
    parents: ['block', 'row', 'row-hug'],
    kids: ['dots', 'uneven', 'over', 'grow'],
  },
  'grid-box': {
    props: {
      'grid-template-columns': [
        '1fr 1fr',
        '20px 1fr',
        '1fr 2fr',
        'auto 1fr',
        'auto auto',
        'min-content 1fr',
        'max-content max-content',
        '30% 70%',
        'repeat(3, 1fr)',
        'repeat(2, 20px 10px)',
        'repeat(auto-fill, 25px)',
        'repeat(auto-fit, minmax(25px, 1fr))',
        'minmax(10px, 30px) 1fr',
        'minmax(0, 1fr) minmax(0, 2fr)',
        'fit-content(20px) 1fr',
        '[a] 20px [b] 1fr [c]',
        'none',
        'subgrid',
      ],
      'grid-template-rows': [
        '20px 30px',
        '1fr 1fr',
        'auto 1fr',
        '50% 50%',
        'repeat(2, minmax(10px, auto))',
        'repeat(auto-fill, 15px)',
      ],
      'grid-auto-rows': ['20px', '1fr', 'minmax(20px, auto)', '10px 20px', 'min-content'],
      'grid-auto-columns': ['20px', '1fr', '10px 20px'],
      'grid-auto-flow': ['row', 'column', 'dense', 'column dense'],
      'grid-template-areas': ["'a b' 'c c'"],
      'grid-template': ['20px 1fr / 1fr 1fr', "'a b' 20px 'c c' 1fr / 1fr 2fr"],
      grid: ['auto-flow / 1fr 1fr', '20px / auto-flow 20px'],
      'justify-items': ALIGNS.slice(1),
      'align-items': ALIGNS.slice(1),
      'place-items': ['center', 'end start'],
      'justify-content': DISTRIBUTES,
      'align-content': DISTRIBUTES,
      'place-content': ['center', 'space-between center'],
      gap: ['5px', '5px 10px', '10%'],
    },
    withs: [
      'display: grid; width: 90px; height: 70px',
      'display: grid; grid-template-columns: 25px 25px; width: 90px; height: 70px',
      'display: grid; grid-template-columns: 1fr 1fr',
      'display: inline-grid; grid-template-rows: 20px 20px',
    ],
    parents: ['block', 'row', 'row-hug'],
    kids: ['dots', 'uneven', 'over'],
  },
  overflow: {
    props: {
      overflow: ['visible', 'hidden', 'clip', 'auto', 'scroll', 'hidden visible'],
      'overflow-x': ['hidden', 'clip', 'auto'],
      'overflow-y': ['hidden', 'clip', 'auto'],
      'box-sizing': ['border-box', 'content-box'],
      visibility: ['visible', 'hidden', 'collapse'],
      'overflow-clip-margin': ['5px'],
    },
    withs: [
      'width: 50px; height: 35px',
      'width: 50px; height: 35px; padding: 5px; border: 3px solid #0f172a; border-radius: 12px',
      'display: flex; width: 50px; height: 35px',
      'max-height: 30px',
    ],
    parents: ['block', 'row', 'column', 'column-tight', 'row-tight'],
    kids: ['over', 'uneven', 'dots'],
  },
  background: {
    props: {
      background: [
        ...COLORS.slice(0, 6),
        `url(${PHOTO}) center / cover`,
        `red url(${PHOTO}) no-repeat 5px 5px / 20px 20px`,
        'linear-gradient(red, blue) padding-box, lime',
        'none',
      ],
      'background-color': COLORS,
      'background-image': IMAGES,
    },
    withs: [
      'width: 60px; height: 40px',
      'width: 60px; height: 40px; border-radius: 12px; border: 4px solid rgba(15, 23, 42, 0.4); padding: 4px',
    ],
    parents: ['row'],
    subjects: ['empty', 'box', 'text'],
  },
  'background-layer': {
    props: {
      'background-size': ['auto', 'cover', 'contain', '20px', '20px 10px', '50%', '50% 25%', 'auto 20px', '100% 100%'],
      'background-position': POSITIONS,
      'background-position-x': ['10px', 'right'],
      'background-position-y': ['10px', 'bottom'],
      'background-repeat': REPEATS,
      'background-origin': ['border-box', 'padding-box', 'content-box'],
      'background-clip': ['border-box', 'padding-box', 'content-box', 'text'],
      'background-attachment': ['scroll', 'fixed', 'local'],
      'background-blend-mode': ['multiply', 'screen'],
    },
    withs: [
      `background: url(${PHOTO}); width: 60px; height: 40px`,
      `background: #fecaca url(${PHOTO}) 0 0 / 25px 15px; width: 60px; height: 40px; border: 4px dashed #0f172a; padding: 5px`,
      'background: linear-gradient(45deg, red, blue) 0 0 / 25px 15px no-repeat; width: 60px; height: 40px; border-radius: 10px',
    ],
    parents: ['row'],
    subjects: ['empty', 'text'],
  },
  border: {
    props: {
      border: ['1px solid red', '3px dashed blue', 'solid', 'none', '0', 'thick double #32a1ce'],
      'border-width': ['1px', '5px', 'thin', 'medium', 'thick', '1px 2px 3px 4px', '0.5px', '0 0 4px'],
      'border-style': [...LINE_STYLES, 'solid dashed dotted double'],
      'border-color': ['red', 'red blue', 'transparent', 'red green blue orange', 'currentColor'],
      'border-top': ['4px solid red'],
      'border-right': ['4px dashed red'],
      'border-bottom': ['4px dotted red'],
      'border-left': ['10px solid red'],
      'border-inline': ['4px solid red'],
      'border-block': ['4px solid red'],
      'border-inline-start': ['4px solid red'],
      'border-image': ['linear-gradient(red, blue) 1', 'linear-gradient(45deg, red, blue) 4 / 6px'],
    },
    withs: [
      'border: 4px solid #0f172a; width: 60px; height: 40px',
      'border: 6px solid #0f172a; border-radius: 14px; width: 60px; height: 40px',
      'border: 4px solid #0f172a',
    ],
    parents: ['row', 'block'],
    subjects: ['box', 'text', 'image', 'button'],
  },
  radius: {
    props: {
      'border-radius': [
        '0',
        '8px',
        '50%',
        '100%',
        '999px',
        '20px 0',
        '4px 8px 12px 16px',
        '10px / 20px',
        '50% 20% / 10% 40%',
        '1em',
        'calc(10% + 4px)',
        '10%',
        '25%',
      ],
      ...cross(
        [
          'border-top-left-radius',
          'border-top-right-radius',
          'border-bottom-right-radius',
          'border-bottom-left-radius',
        ],
        ['12px', '50%', '20px 8px', '0'],
      ),
      'border-start-start-radius': ['12px'],
      'corner-shape': ['squircle', 'bevel'],
    },
    withs: [
      'width: 60px; height: 40px',
      'width: 60px; height: 40px; border: 5px solid #0f172a; overflow: hidden',
      'width: 60px; height: 40px; border-radius: 6px',
      'width: 50%; height: 50%',
      '',
    ],
    parents: ['row', 'block', 'row-hug'],
    subjects: ['box', 'text', 'image'],
  },
  shadow: {
    props: {
      'box-shadow': [
        '3px 3px red',
        '0 4px 8px rgba(0, 0, 0, 0.5)',
        '0 0 0 3px blue',
        'inset 0 2px 6px rgba(0, 0, 0, 0.7)',
        'inset 4px 0 red',
        '0 0 10px 4px lime',
        '2px 2px red, -2px -2px blue',
        '0 0 6px -2px black',
        'inset 0 0 0 2px red, 0 2px 4px black',
        'none',
        '1em 0 0 currentColor',
      ],
      outline: [
        '2px solid red',
        '3px dashed blue',
        '2px dotted red',
        '4px double red',
        'none',
        'auto',
        'thick groove red',
      ],
      'outline-offset': ['0', '4px', '-6px'],
      'outline-width': ['1px', 'thick'],
      'outline-color': ['red', 'currentColor'],
      'outline-style': LINE_STYLES,
    },
    withs: [
      'width: 50px; height: 30px; margin: 15px',
      'width: 50px; height: 30px; margin: 15px; border-radius: 10px; outline: 3px solid #0f172a',
      'margin: 15px; outline: 2px solid #0f172a',
    ],
    parents: ['row'],
    subjects: ['box', 'text', 'image'],
  },
  effect: {
    props: {
      opacity: ['0', '0.5', '30%', '1', '1.5'],
      filter: FILTERS,
      'backdrop-filter': FILTERS,
      'mix-blend-mode': BLENDS,
      'clip-path': SHAPES,
      'mask-image': IMAGES.slice(1, 12),
      mask: [
        'linear-gradient(black, transparent)',
        'linear-gradient(black, black) center / 50% 50% no-repeat',
        'radial-gradient(circle, black 40%, transparent 41%)',
      ],
    },
    withs: [
      'width: 60px; height: 40px; margin: -4px 10px',
      'width: 60px; height: 40px; margin: 10px; border-radius: 12px; border: 4px solid #7c3aed',
    ],
    parents: ['row'],
    subjects: ['box', 'text', 'image'],
  },
  mask: {
    props: {
      'mask-size': ['50%', '20px 10px', 'cover', 'contain'],
      'mask-position': POSITIONS,
      'mask-repeat': REPEATS,
      'mask-mode': ['luminance'],
      'mask-composite': ['intersect'],
      'mask-origin': ['content-box'],
      'mask-clip': ['content-box'],
    },
    with: 'mask-image: linear-gradient(45deg, black, transparent); mask-size: 25px 15px; width: 60px; height: 40px; padding: 5px; border: 3px solid #0f172a',
    parents: ['row'],
    subjects: ['box', 'image'],
  },
  transform: {
    props: {
      transform: TRANSFORMS,
      translate: ['10px', '10px 5px', '50% -20%'],
      rotate: ['30deg', '-0.1turn', 'x 40deg', '1 1 0 40deg'],
      scale: ['1.3', '0.5 1.2', '-1 1', '80%'],
      'transform-origin': ['center', 'left top', '0 0', '100% 50%', '10px 20px', 'right', 'bottom', '50% 50% 10px'],
      'transform-box': ['content-box', 'border-box'],
      'transform-style': ['flat', 'preserve-3d'],
      perspective: ['none', '100px'],
      'perspective-origin': ['left', '20% 80%'],
      'backface-visibility': ['visible', 'hidden'],
      zoom: ['1.5', '0.5'],
    },
    withs: [
      'width: 40px; height: 30px; margin: 20px',
      'width: 40px; height: 30px; margin: 20px; transform: rotate(20deg)',
      'width: 40px; height: 30px; margin: 20px; transform: perspective(80px) rotateY(150deg)',
      'margin: 20px',
    ],
    parents: ['row', 'block'],
    subjects: ['box', 'text', 'image'],
  },
  object: {
    props: {
      'object-fit': ['fill', 'contain', 'cover', 'none', 'scale-down'],
      'object-position': POSITIONS,
      'image-rendering': ['pixelated', 'auto'],
    },
    withs: [
      'width: 60px; height: 60px; object-fit: contain',
      'width: 80px; height: 20px; object-fit: cover',
      'width: 60px; height: 60px; object-fit: none; padding: 6px; border: 2px solid red; border-radius: 12px',
    ],
    parents: ['row'],
    subjects: ['image'],
  },
}

// Text is drawn on a paragraph, a box with bare text, a span in a paragraph and a paragraph that
// inherits it.
const FAMILIES = [
  'Lora',
  "'JetBrains Mono'",
  "'Playfair Display', serif",
  "'Space Grotesk'",
  'Inter',
  "Missing, 'Lora'",
  'inherit',
]
const TEXT = {
  color: COLORS,
  'font-family': FAMILIES,
  'font-size': [
    '10px',
    '18px',
    '13.5px',
    '1.5em',
    '1.2rem',
    '120%',
    'small',
    'x-large',
    'larger',
    'calc(8px + 0.5em)',
    'clamp(10px, 2vw, 20px)',
  ],
  'font-weight': ['100', '300', '400', '500', '600', '700', '900', 'normal', 'bold', 'bolder', 'lighter', '550'],
  'font-style': ['normal', 'italic', 'oblique', 'oblique 20deg'],
  'font-stretch': ['condensed'],
  font: ['italic 700 14px/20px Lora', '16px Inter', '600 1.2em/1.5 Inter', 'small-caps 14px Inter'],
  'font-variant-numeric': [
    'tabular-nums',
    'slashed-zero',
    'oldstyle-nums',
    'diagonal-fractions',
    'ordinal',
    'lining-nums tabular-nums',
  ],
  'font-variant-caps': ['small-caps', 'all-small-caps'],
  'font-variant-ligatures': ['none', 'discretionary-ligatures'],
  'font-variant-position': ['super', 'sub'],
  'font-variant': ['small-caps', 'tabular-nums'],
  'font-feature-settings': ["'tnum'", "'ss01', 'cv11'", "'liga' 0", "'zero' 1", 'normal'],
  'font-variation-settings': ["'wght' 650"],
  'font-kerning': ['none', 'normal'],
  'font-synthesis': ['none'],
  'line-height': ['normal', '1', '1.5', '2', '20px', '150%', '1.2em', '0.8', '0'],
  'letter-spacing': ['normal', '2px', '-0.5px', '0.1em', '-0.02em', '0.5px'],
  'word-spacing': ['normal', '5px', '-2px', '0.5em'],
  'text-indent': ['10px', '-5px', '20%', '1em', '1em hanging', '1em each-line'],
  'text-align': ['left', 'right', 'center', 'justify', 'start', 'end', 'match-parent'],
  'text-align-last': ['auto', 'right', 'center', 'justify', 'end'],
  'text-justify': ['none', 'inter-character'],
  'text-decoration': [
    'underline',
    'underline red',
    'line-through 2px',
    'overline dotted blue',
    'underline wavy red',
    'underline overline',
    'none',
    'underline dashed 3px lime',
  ],
  'text-decoration-line': ['underline', 'overline', 'line-through', 'underline line-through', 'none'],
  'text-decoration-style': ['solid', 'double', 'dotted', 'dashed', 'wavy'],
  'text-decoration-color': ['red', 'currentColor', 'rgba(255, 0, 0, 0.4)'],
  'text-decoration-thickness': ['auto', 'from-font', '1px', '4px', '0.2em', '10%'],
  'text-decoration-skip-ink': ['none', 'auto'],
  'text-underline-offset': ['auto', '4px', '0.3em', '-2px', '20%'],
  'text-underline-position': ['under', 'from-font'],
  'text-emphasis': ['dot red', 'filled sesame'],
  'text-transform': ['none', 'uppercase', 'lowercase', 'capitalize', 'full-width'],
  'text-shadow': [
    '1px 1px red',
    '2px 2px 3px rgba(0, 0, 0, 0.5)',
    '0 0 4px blue',
    '1px 1px red, -1px -1px blue',
    'none',
  ],
  'white-space': ['normal', 'nowrap', 'pre', 'pre-wrap', 'pre-line', 'break-spaces'],
  'white-space-collapse': ['collapse', 'preserve', 'preserve-breaks'],
  'word-break': ['normal', 'break-all', 'keep-all', 'break-word', 'auto-phrase'],
  'overflow-wrap': ['normal', 'break-word', 'anywhere'],
  'word-wrap': ['break-word'],
  'line-break': ['anywhere', 'strict'],
  hyphens: ['none', 'manual', 'auto'],
  'text-wrap': ['wrap', 'nowrap', 'balance', 'pretty', 'stable'],
  'text-wrap-mode': ['wrap', 'nowrap'],
  'text-wrap-style': ['balance', 'pretty'],
  'text-overflow': ['clip', 'ellipsis', "'--'"],
  'line-clamp': ['1', '2'],
  '-webkit-line-clamp': ['2'],
  'tab-size': ['2', '20px'],
  direction: ['rtl', 'ltr'],
  'writing-mode': ['vertical-rl', 'vertical-lr'],
  'text-orientation': ['upright'],
  'unicode-bidi': ['bidi-override'],
  'vertical-align': ['baseline', 'top', 'middle', 'bottom', 'sub', 'super', 'text-top', 'text-bottom', '5px', '-20%'],
  '-webkit-text-stroke': ['1px red', '2px blue'],
  '-webkit-text-fill-color': ['red', 'transparent'],
  'paint-order': ['stroke fill'],
  'column-count': ['2'],
  columns: ['30px'],
  'text-box-trim': ['trim-both'],
  'text-box': ['trim-both cap alphabetic'],
  'initial-letter': ['2'],
  'hanging-punctuation': ['first'],
  float: ['left', 'right', 'none'],
  clear: ['both'],
  'list-style-type': ['disc', 'decimal', 'square', 'circle', 'none', 'lower-alpha', 'upper-roman', "'> '"],
}
const TEXT_WITHS = {
  '': '',
  'text-overflow': 'overflow: hidden; white-space: nowrap',
  'line-clamp': 'display: -webkit-box; -webkit-box-orient: vertical; overflow: hidden',
  '-webkit-line-clamp': 'display: -webkit-box; -webkit-box-orient: vertical; overflow: hidden',
  'text-decoration-style': 'text-decoration-line: underline',
  'text-decoration-color': 'text-decoration-line: underline',
  'text-decoration-thickness': 'text-decoration-line: underline',
  'text-decoration-skip-ink': 'text-decoration-line: underline',
  'text-underline-offset': 'text-decoration-line: underline',
  'text-underline-position': 'text-decoration-line: underline',
  'text-wrap-style': 'width: 90px',
  'text-orientation': 'writing-mode: vertical-rl',
  'paint-order': '-webkit-text-stroke: 3px red',
  'list-style-type': 'display: list-item; margin-left: 24px',
  'letter-spacing': 'font-size: 13px',
}
const SENTENCE = 'Quick (fox) jumped 0123 over  lazyunbreakabledogs, ffi Ag'
const TEXT_FORMS = {
  paragraph: (id, style) => `<p data-name="${id}s" style="font-size: 13px; ${style}">${SENTENCE}</p>`,
  words: (id, style) =>
    `<div data-name="${id}s" style="font-size: 13px; background: #e0f2fe; ${style}">${SENTENCE}</div>`,
  span: (id, style) =>
    `<p style="font-size: 13px">Quick <span data-name="${id}s" style="${style}">brown fox</span> jumps over lazy dogs</p>`,
  inherited: (id, style) =>
    `<div data-name="${id}s" style="font-size: 13px; ${style}"><p>${SENTENCE}</p><div style="padding: 2px"><span>More</span> of <b>it</b></div></div>`,
  row: (id, style) =>
    `<div style="display: flex; gap: 4px; width: 110px; background: #f1f5f9"><div style="width: 12px; height: 12px; background: #3b82f6"></div><span data-name="${id}s" style="font-size: 13px; min-width: 0; ${style}">${SENTENCE}</span></div>`,
  button: (id, style) =>
    `<button data-name="${id}s" style="font-family: Inter; font-size: 13px; ${style}">Press it</button>`,
}

// --- Writing them.

const manifest = {}
let sheet = null
let sheets = {}

// cell adds a case to a group's sheets: components it defines, its HTML, and what it is.
function cell(group, make, about, alone = false) {
  sheet = sheets[group] ??= { cells: [], count: 0 }
  const at = sheet.cells.length
  const id = `c${at}`
  const { components = '', html } = make(id, `C${at}`)
  sheet.cells.push({ components, html, about })
  if (alone || sheet.cells.length === COLUMNS * ROWS) flush(group)
}

function flush(group) {
  const { cells, count } = sheets[group]
  if (cells.length === 0) return
  const name = `${String(count).padStart(3, '0')}`
  const rows = Math.ceil(cells.length / COLUMNS)
  const lines = [`<!-- ${COLUMNS * (CELL_W + 10)}x${rows * (CELL_H + 10)} -->`]
  for (const { components } of cells) if (components) lines.push(components)
  cells.forEach(({ html }, i) => {
    const x = (i % COLUMNS) * (CELL_W + 10)
    const y = Math.floor(i / COLUMNS) * (CELL_H + 10)
    lines.push(
      `<div data-name="c${i}" style="position: absolute; left: ${x}px; top: ${y}px; width: ${CELL_W}px; height: ${CELL_H}px; overflow: hidden; background: #ffffff">${html}</div>`,
    )
  })
  fs.mkdirSync(path.join(out, group), { recursive: true })
  fs.writeFileSync(path.join(out, group, name + '.html'), lines.join('\n') + '\n')
  manifest[`${group}/${name}`] = cells.map((c) => c.about)
  sheets[group] = { cells: [], count: count + 1 }
}

const join = (...styles) => styles.filter(Boolean).join('; ')
const quote = (style) => style.replaceAll('"', '&quot;')

// A component's root is a flex column, where a div is a block and display: flex a row. One that sets
// display itself has a row too, but where it is placed it stays a column.
const asRoot = (style, form) => {
  const display = style.match(/(?:^|;)\s*display:\s*([\w-]+)/)?.[1]
  if (!display) return join('display: block', style)
  if (form === 'placed' && display.includes('flex') && !/flex-(direction|flow)/.test(style))
    return join(style, 'flex-direction: row')
  return style
}
const PLACES =
  /^(width|height|min-|max-|flex(-grow|-shrink|-basis)?$|margin|position|left|right|top|bottom|inset|z-index|align-self|justify-self|place-self|grid-(column|row|area)(-|$)|order|aspect-ratio|transform$|rotate|scale|translate|opacity)/
const split = (style) => {
  const placing = []
  const own = []
  for (const decl of style
    .split(/;(?![^(]*\))/)
    .map((d) => d.trim())
    .filter(Boolean)) {
    ;(PLACES.test(decl.split(':')[0]) ? placing : own).push(decl)
  }
  return [placing.join('; '), own.join('; ')]
}

// element writes the element under test. form is how: plain, placed (a component with all of the
// style where it is placed) or root (with what isn't about its place in the component itself).
function element(id, component, subject, style, form, content = subject.content) {
  const own = join(subject.style, style)
  if (form === 'plain') {
    const open = `<${subject.tag} data-name="${id}s"${subject.attrs ?? ''} style="${quote(own)}">`
    return { html: subject.void ? open : `${open}${content}</${subject.tag}>` }
  }

  const rooted = asRoot(own, form)
  const [placing, inside] = split(rooted)
  const root = form === 'placed' ? '' : inside
  const place = form === 'placed' ? rooted : placing
  return {
    components: `<template data-component="${component}" style="${quote(join('width: fit-content; height: fit-content', root))}">${content}</template>`,
    html: `<${component} data-name="${id}s" style="${quote(place)}"/>`,
  }
}

const FORMS = ['plain', 'placed', 'root']
const COMPONENTS = new Set(['empty', 'box', 'flex', 'words'])
const BEFORE = (id) => `<div data-name="${id}a" style="width: 14px; height: 12px; background: #94a3b8"></div>`
const AFTER = (id) => `<div data-name="${id}b" style="width: 12px; height: 14px; background: #64748b"></div>`

// The app places an absolute box in its parent and warns when that has no position, where a browser
// would look further up, so the parents of absolute boxes here have one.
function parentStyle(style, html) {
  const holdsAbsolute = /position:\s*absolute/.test(html)
  return holdsAbsolute && !/position:/.test(style) ? join(style, 'position: relative') : style
}

function inParent(id, parent, made) {
  return {
    components: made.components,
    html: `<div data-name="${id}p" style="${parentStyle(PARENTS[parent], made.html)}; background-color: #e2e8f0">${BEFORE(id)}${made.html}${AFTER(id)}</div>`,
  }
}

for (const [table, spec] of Object.entries(TABLES)) {
  for (const [prop, values] of Object.entries(spec.props)) {
    for (const value of values) {
      for (const extra of spec.withs ?? [spec.with ?? '']) {
        const style = join(extra, `${prop}: ${value}`)
        for (const parent of spec.parents) {
          const cases = spec.kids
            ? spec.kids.map((k) => [`box of ${k}`, { ...SUBJECTS.box, content: KIDS[k] }, true])
            : spec.subjects.map((s) => [s, SUBJECTS[s], COMPONENTS.has(s)])
          for (const [subjectName, subject, component] of cases) {
            for (const form of component ? FORMS : ['plain']) {
              cell(
                `matrix-${table}`,
                (id, name) => inParent(id, parent, element(id, name, subject, style, form)),
                { prop, value, with: extra, parent, subject: subjectName, form },
                spec.alone,
              )
            }
          }
        }
      }
    }
  }
}

for (const [prop, values] of Object.entries(TEXT)) {
  for (const value of values) {
    const style = join(TEXT_WITHS[prop] ?? '', `${prop}: ${value}`)
    for (const [form, write] of Object.entries(TEXT_FORMS)) {
      cell('matrix-text', (id) => ({ html: write(id, quote(style)) }), {
        prop,
        value,
        with: TEXT_WITHS[prop] ?? '',
        parent: 'cell',
        subject: form,
        form: 'plain',
      })
    }
    for (const form of ['placed', 'root']) {
      const words = { tag: 'div', style: 'font-size: 13px', content: `<p>${SENTENCE}</p>` }
      cell('matrix-text', (id, name) => element(id, name, words, style, form), {
        prop,
        value,
        with: TEXT_WITHS[prop] ?? '',
        parent: 'cell',
        subject: 'component',
        form,
      })
    }
  }
}

// --- Random combinations.

// mulberry32: the same numbers every run.
function randoms(seed) {
  let state = seed >>> 0
  const next = () => {
    state = (state + 0x6d2b79f5) >>> 0
    let t = state
    t = Math.imul(t ^ (t >>> 15), t | 1)
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61)
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
  return { pick: (list) => list[Math.floor(next() * list.length)], chance: (p) => next() < p }
}

const FUZZ_ITEM = {
  width: ['20px', '35px', '50%', '80%', 'auto', 'fit-content', '100%', 'calc(100% - 20px)', '60px'],
  height: ['12px', '25px', '50%', 'auto', '100%', '40px'],
  'min-width': ['0', '30px', '40%'],
  'max-width': ['25px', '50%', '100%'],
  'min-height': ['0', '20px', '30%'],
  'max-height': ['15px', '50%'],
  flex: ['1', 'none', 'auto', '0 0 30px', '1 1 0', '2 1 20px'],
  'flex-shrink': ['0', '2'],
  'flex-grow': ['1', '0.5'],
  'align-self': ['center', 'flex-end', 'stretch', 'flex-start', 'baseline'],
  'justify-self': ['center', 'end', 'stretch'],
  margin: ['4px', '0 auto', 'auto', '-4px', '0 0 0 auto', '5%'],
  padding: ['4px', '3px 8px', '5%'],
  border: ['2px solid #0f172a', '1px solid #0f172a'],
  'border-radius': ['6px', '50%', '10%'],
  'aspect-ratio': ['1', '2 / 1'],
  position: ['relative', 'absolute'],
  left: ['5px', '20%'],
  top: ['5px', '20%'],
  right: ['5px', '10%'],
  bottom: ['5px'],
  overflow: ['hidden'],
  'box-sizing': ['content-box'],
  'grid-column': ['span 2', '1 / -1', '2'],
  'grid-row': ['span 2'],
  transform: ['translate(5px, 20%)', 'rotate(10deg)', 'scale(0.8)'],
  opacity: ['0.6'],
  'font-size': ['10px', '15px'],
  'line-height': ['1', '18px'],
  'text-align': ['center', 'right'],
  'white-space': ['nowrap'],
}
const FUZZ_BOX = {
  display: ['flex', 'flex', 'flex', 'grid', 'block', 'inline-flex'],
  'flex-direction': ['row', 'column', 'column'],
  'flex-wrap': ['wrap', 'nowrap', 'nowrap'],
  gap: ['4px', '2px 6px', '5%'],
  'align-items': ['center', 'flex-start', 'flex-end', 'stretch', 'baseline'],
  'justify-content': ['center', 'flex-end', 'space-between', 'space-evenly'],
  'align-content': ['center', 'space-between', 'flex-start'],
  'grid-template-columns': [
    '1fr 1fr',
    '20px 1fr',
    'auto auto',
    'repeat(3, minmax(0, 1fr))',
    'repeat(auto-fit, minmax(20px, 1fr))',
  ],
  'grid-template-rows': ['auto 1fr', '20px 20px'],
  'justify-items': ['center', 'start'],
}
const FILLS = ['#3b82f6', '#10b981', '#f59e0b', '#ef4444', '#8b5cf6', '#ec4899', '#14b8a6']

for (let seed = 1; seed <= seeds; seed++) {
  const { pick, chance } = randoms(seed)
  let names = 0
  const some = (table, p) =>
    Object.entries(table).flatMap(([prop, values]) => (chance(p) ? [`${prop}: ${pick(values)}`] : []))
  cell(
    'fuzz',
    (id, component) => {
      const components = []
      const make = (depth) => {
        const name = `${id}n${names++}`
        const container = depth < 2 && (depth === 0 || chance(0.4))
        let style = join(...(container ? some(FUZZ_BOX, 0.4) : []), ...some(FUZZ_ITEM, depth === 0 ? 0.08 : 0.12))
        if (depth === 0)
          style = join(
            `width: ${pick(['100px', '110px', '70px'])}`,
            chance(0.6) ? `height: ${pick(['80px', '50px'])}` : '',
            style,
          )
        style = join(`background: ${pick(FILLS)}`, style)

        const text = !container && chance(0.4)
        const content = container
          ? Array.from({ length: pick([1, 2, 3, 3]) }, () => make(depth + 1)).join('')
          : text
            ? pick(['Hi', 'Some words', 'Longer words that wrap'])
            : chance(0.5)
              ? '<div style="width: 12px; height: 9px; background: #0f172a"></div>'
              : ''
        if (text) style = join('font-size: 12px', style)
        if (container) style = parentStyle(style, content)
        if (depth > 0 && chance(0.35)) {
          const made = `${component}X${names++}`
          const [placing, inside] = split(asRoot(style))
          const placed = chance(0.5)
          components.push(
            `<template data-component="${made}" style="${join('width: fit-content; height: fit-content', placed ? '' : inside)}">${content}</template>`,
          )
          return `<${made} data-name="${name}" style="${placed ? asRoot(style, 'placed') : placing}"/>`
        }
        return `<div data-name="${name}" style="${style}">${content}</div>`
      }
      const html = make(0)
      return { components: components.join('\n'), html }
    },
    { seed },
  )
}

// --- The handmade fixtures, with their elements as components.

const VOID = new Set(['img', 'br', 'hr', 'input'])
function parse(html) {
  const root = { attrs: {}, kids: [], start: 0, end: html.length }
  const stack = [root]
  for (const m of html.matchAll(/<!--[\s\S]*?-->|<(\/?)([a-zA-Z][\w-]*)((?:\s+[\w:-]+(?:="[^"]*")?)*)\s*(\/?)>/g)) {
    if (m[2] === undefined) continue
    const [, close, tag, attrs, self] = m
    if (close) {
      while (stack.length > 1) {
        const node = stack.pop()
        node.contentEnd = m.index
        node.end = m.index + m[0].length
        if (node.tag === tag) break
      }
      continue
    }
    const node = {
      tag,
      kids: [],
      start: m.index,
      content: m.index + m[0].length,
      contentEnd: m.index + m[0].length,
      end: m.index + m[0].length,
      attrs: Object.fromEntries([...attrs.matchAll(/([\w:-]+)="([^"]*)"/g)].map((a) => [a[1], a[2]])),
    }
    stack.at(-1).kids.push(node)
    if (!self && !VOID.has(tag)) stack.push(node)
  }
  return root
}

for (const group of ['layout', 'paint', 'effects', 'text', 'elements']) {
  for (const file of fs.readdirSync(path.join(here, group))) {
    if (!file.endsWith('.html')) continue
    const source = fs.readFileSync(path.join(here, group, file), 'utf8')
    const head = source.match(/^<!--[\s\S]*?-->\s*(<!-- hits[\s\S]*?-->\s*)?/)[0]
    const html = source.slice(head.length)

    for (const depth of ['leaf', 'top']) {
      for (const form of ['placed', 'root']) {
        const named = (node) => node.kids.some((k) => 'data-name' in k.attrs || named(k))
        const taken = []
        const walk = (node) => {
          for (const kid of node.kids) {
            const plain = kid.tag === 'div' && Object.keys(kid.attrs).sort().join() === 'data-name,style'
            if (plain && (depth === 'top' || !named(kid))) taken.push(kid)
            else walk(kid)
          }
        }
        walk(parse(html))
        if (taken.length === 0) continue

        let components = ''
        let body = ''
        let at = 0
        taken.forEach((node, i) => {
          const rooted = asRoot(node.attrs.style.trim().replace(/;$/, ''), form)
          const [placing, inside] = split(rooted.replaceAll('&quot;', "'"))
          const root = form === 'root' ? inside : ''
          const place = form === 'root' ? placing : rooted
          components += `<template data-component="Zz${i}" style="${join('width: fit-content; height: fit-content', root)}">${html.slice(node.content, node.contentEnd)}</template>\n`
          body += html.slice(at, node.start) + `<Zz${i} data-name="${node.attrs['data-name']}" style="${place}"/>`
          at = node.end
        })
        const dir = path.join(out, `placed-${group}`)
        fs.mkdirSync(dir, { recursive: true })
        fs.writeFileSync(
          path.join(dir, `${path.basename(file, '.html')}-${depth}-${form}.html`),
          head + components + body + html.slice(at),
        )
      }
    }
  }
}

for (const group of Object.keys(sheets)) flush(group)
fs.writeFileSync(path.join(out, 'manifest.json'), JSON.stringify(manifest))
