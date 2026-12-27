#!/usr/bin/env node
// QuickShot capture entry point. Uses the installed IBR package, never a global npm command.
const fs = require('node:fs')
const os = require('node:os')
const {join, resolve, dirname} = require('node:path')
const {pathToFileURL, fileURLToPath} = require('node:url')
const {parseArgs} = require('node:util')
const {randomUUID} = require('node:crypto')
const {spawnSync} = require('node:child_process')
const home = os.homedir()
const tools = join(home, '.local/share/quickshot')
const root = join(tools, 'ibr')
const cli = '/Applications/QuickShot.app/Contents/Helpers/quickshot-cli'
const chrome = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const [command, ...args] = process.argv.slice(2)
const usage = `Save a new PNG in ~/Pictures/QuickShot or specify --output FILE.png

  quickshot web URL_OR_HTML [--viewport WIDTHxHEIGHT|mobile|desktop]
                [--wait-for CSS] [--selector CSS | --full-page]
  quickshot et PANE_ID [--socket PATH] [--workspace] [--viewport WIDTHxHEIGHT]
                 [--expect TEXT]
  quickshot app rune|webkit PRIVATE_BRIDGE_DIRECTORY
  quickshot preview FRAME.png REFERENCE.png --size WIDTHxHEIGHT
  quickshot simulator BOOTED_DEVICE_UDID
  quickshot window PID WINDOW_ID
  quickshot status
  quickshot windows --pid PID

Web, app exports and simulator captures work independently of the desktop.
Window capture needs a visible window and Screen Recording access.
For region capture, library, copy and MCP use quickshot-cli --help.`

function check(ok, message) {
  if (!ok) throw new Error(message)
}
function run(file, argv) {
  const r = spawnSync(file, argv, {encoding:'utf8', timeout:30000, maxBuffer:8*1024*1024})
  if (r.error) throw r.error
  if (r.status !== 0) {
    let reason = r.stderr.trim()
    try { reason = JSON.parse(r.stdout).error.message } catch {}
    throw new Error(reason || 'Capture failed. Check the target and permissions.')
  }
  return r.stdout.trim()
}
function quick(...argv) {
  const reply = JSON.parse(run(cli, argv))
  check(reply.ok, reply.error?.message || 'QuickShot failed')
  return reply.result
}
function targetURL(input) {
  if (!/^[a-z][a-z0-9+.-]*:/i.test(input)) input = pathToFileURL(resolve(input)).href
  const url = new URL(input)
  check(['file:', 'http:', 'https:'].includes(url.protocol) && !url.username && !url.password,
        'Choose a local page or an HTTP(S) URL without embedded credentials.')
  if (url.protocol === 'file:') check(fs.statSync(fileURLToPath(url)).isFile(), 'Choose an HTML file.')
  return url.href
}
function viewportFor(ibr, name='desktop') {
  if (Object.hasOwn(ibr.VIEWPORTS, name)) return ibr.VIEWPORTS[name]
  check(/^[1-9]\d{0,4}x[1-9]\d{0,4}$/.test(name), 'Use a viewport such as 1440x900 or mobile.')
  const [width,height] = name.split('x').map(Number)
  check(width*height <= 32000000 && Math.max(width,height) <= 16384, 'Choose a smaller viewport.')
  return {...ibr.VIEWPORTS.desktop, name, width, height}
}
async function capture(dir, positionals, options) {
  const [a,b] = positionals
  const file = join(dir, 'capture.png')
  if (command === 'et') {
    const {PNG} = require(require.resolve('pngjs',{paths:[fs.realpathSync(root)]}))
    return require('./easy-terminal.cjs')({pane:a,options,tools,dir,PNG})
  }
  const ibr = require(root)
  if (command === 'web') {
    const url = targetURL(a)
    const viewport = viewportFor(ibr, options.viewport)
    check(!(options.selector && options['full-page']), 'Choose --selector or --full-page.')
    await ibr.captureScreenshot({url, viewport, outputPath:file, headed:false,
      browserMode:'local', chromePath:chrome, fullPage:!!options['full-page'],
      waitFor:options['wait-for'], selector:options.selector})
    const expected = options.selector || options['full-page'] ? undefined :
      [viewport.width*viewport.deviceScaleFactor, viewport.height*viewport.deviceScaleFactor]
    return {file, source:'ibr-headless-chrome', viewport, expected}
  }
  if (command === 'app') {
    check(['rune','webkit'].includes(a), 'Choose rune or webkit and its private bridge directory.')
    const app = await ibr.connectApp(a, resolve(b))
    const result = await ibr.captureApp(app, dir)
    check(result.matchingFrames === 2, 'App frames differ. Wait for a stable view.')
    return {file:result.screenshotPath, source:'ibr-'+a, matchingFrames:2,
            expected:[result.width,result.height]}
  }
  if (command === 'preview') {
    check(/^[1-9]\d*x[1-9]\d*$/.test(options.size), 'Specify --size in physical pixels, such as 1440x900.')
    const x = fs.statSync(a), y = fs.statSync(b)
    check(x.isFile() && y.isFile() && (x.dev !== y.dev || x.ino !== y.ino),
          'Supply two separate renders of the view.')
    run(process.execPath,[join(root,'dist/bin/ibr.js'),'validate:screenshot',resolve(a),
      '--reference',resolve(b),'--size',options.size,'--output-file',file])
    return {file, source:'app-preview', validation:'ibr-reference', expected:options.size.split('x').map(Number)}
  }
  if (command === 'simulator') {
    check(/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(a), 'Use a booted simulator UDID.')
    run('/usr/bin/xcrun',['simctl','io',a,'screenshot','--type=png',file])
    return {file, source:'simulator-framebuffer', device:a}
  }
  check([a,b].every(n=>/^[1-9]\d{0,9}$/.test(n)), 'Use quickshot window PID WINDOW_ID.')
  const status = quick('status')
  check(status.screenRecording === 'granted',status.permissionHelp)
  const checkOwner = () => check(quick('windows','--pid',a).windows.some(
    w=>w.pid===Number(a) && w.id===Number(b)), 'Window unavailable. Check quickshot windows --pid '+a)
  checkOwner()
  const candidate = join(dir,'candidate.png')
  const reference = join(dir,'reference.png')
  quick('capture','--window',b,'--pid',a,'--output',candidate)
  const size = run(join(tools,'ibr-ax-extract'),['--window-reference',b,reference])
  checkOwner()
  run(process.execPath,[join(root,'dist/bin/ibr.js'),'validate:screenshot',candidate,
    '--reference',reference,'--size',size,'--output-file',file])
  return {file, source:'quickshot-window', pid:Number(a), window:Number(b),
          validation:'ibr-window-reference', expected:size.split('x').map(Number)}
}
async function main() {
  if (!command || ['help','-h','--help'].includes(command)) return console.log(usage)
  if (['status','windows'].includes(command)) return console.log(run(cli,[command,...args]))
  const arity = new Map([['et',1],['web',1],['app',2],['preview',2],['window',2],['simulator',1]])
  check(arity.has(command), 'Unknown command. Run quickshot --help.')
  const string = {type:'string'}
  const {values,positionals} = parseArgs({args,allowPositionals:true,
    options:{output:string,...(command==='et' ? {socket:string,viewport:string,workspace:{type:'boolean'},expect:string} : {}),
      ...(command==='preview' ? {size:string} : {}),
      ...(command==='web' ? {viewport:string,selector:string,
      'wait-for':string,'full-page':{type:'boolean'}} : {})}})
  check(positionals.length===arity.get(command) && positionals.every(Boolean),
        'Check the target arguments with quickshot --help.')
  const dest = values.output !== undefined ? resolve(values.output) :
    join(home,'Pictures/QuickShot','Agent capture '+randomUUID()+'.png')
  check(/\.png$/i.test(dest), 'Choose a new .png file.')
  check(!fs.existsSync(dest),'File exists. Choose a new --output path.')
  process.umask(0o077)
  fs.mkdirSync(dirname(dest),{recursive:true,mode:0o700})
  const dir = fs.mkdtempSync(join(os.tmpdir(),'quickshot-'))
  try {
    if (process.stderr.isTTY) console.error('Capturing '+command+'…')
    const {file,expected,...info} = await capture(dir,positionals,values)
    const bytes = fs.readFileSync(file)
    const {PNG} = require(require.resolve('pngjs',{paths:[fs.realpathSync(root)]}))
    const {width,height,data} = PNG.sync.read(bytes)
    check(data.some((v,i) => v !== data[i%4]), 'Solid image. Check the target and wait for visible content.')
    check(!expected || (width===expected[0] && height===expected[1]),
          'Unexpected image dimensions. Got '+width+'x'+height+', expected '+expected?.join('x'))
    // Publish complete bytes only, without replacing a concurrent writer.
    const stage = fs.mkdtempSync(join(dirname(dest),'.quickshot-'))
    try {
      const tmp = join(stage,'image.png')
      fs.writeFileSync(tmp,bytes,{flag:'wx',mode:0o600})
      fs.linkSync(tmp,dest)
    } finally { fs.rmSync(stage,{recursive:true,force:true}) }
    console.log(JSON.stringify({ok:true,path:dest,width,height,...info,visualVerification:'not_performed'}))
  } finally { fs.rmSync(dir,{recursive:true,force:true}) }
}
main().catch(error=>{
  console.error(JSON.stringify({ok:false,source:command,error:error.message}))
  process.exitCode=1
})
