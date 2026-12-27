// Render the selected Easy Terminal pane using its native, view-only Rune client.
// Never request desktop access, type into a session, or resize the PTY.
const fs = require('node:fs')
const {join, isAbsolute} = require('node:path')
const {createConnection} = require('node:net')
const {spawnSync} = require('node:child_process')

async function findPane(socket, pane) {
  const channel = createConnection({path: socket})
  const timer = setTimeout(()=>channel.destroy(new Error('Easy Terminal did not answer.')),5000)
  let data = ''
  try {
    channel.setEncoding('utf8')
    channel.write(JSON.stringify({id:'qs',method:'workspace.snapshot',
      params:{event_limit:0,include_events:false}})+'\n')
    for await (const chunk of channel) {
      data += chunk
      if (data.length > 16*1024*1024) throw Error('Easy Terminal snapshot too large.')
      if (data.includes('\n')) break
    }
    const {result,id} = JSON.parse(data.split('\n')[0])
    if (id!=='qs' || result?.type!=='workspace_snapshot') throw Error('Easy Terminal snapshot unavailable.')
    const {panes,workspaces} = result.snapshot
    const matches = panes.filter(p=>p.pane_id===pane && p.liveness==='live')
    if (matches.length!==1) throw Error('Choose one live Easy Terminal pane ID.')
    return {target:matches[0],first:workspaces[0]?.workspace_id}
  } finally { clearTimeout(timer); channel.destroy() }
}

function node(tree,key) {
  if (tree.key===key) return tree
  for (const child of tree.children||[]) {
    const found = node(child,key)
    if (found) return found
  }
}

module.exports = async function captureET({pane,options,tools,dir,PNG}) {
  if (!/^[a-zA-Z0-9][a-zA-Z0-9_.:-]{0,127}$/.test(pane)) throw Error('Specify an Easy Terminal pane ID.')
  const socket = options.socket ?? process.env.PTYD_SOCKET_PATH
  if (!socket || !isAbsolute(socket)) throw Error('Run from the pane or supply --socket /absolute/path/to/ptyd.sock.')
  const st = fs.lstatSync(socket)
  if (!st.isSocket() || st.uid!==process.getuid()) throw Error('Use an Easy Terminal socket owned by this account.')
  const {target,first} = await findPane(socket,pane)
  const size = options.viewport ?? '1600x1000'
  if (!/^\d{3,4}x\d{3,4}$/.test(size)) throw Error('Use --viewport WIDTHxHEIGHT.')
  const [w,h] = size.split('x').map(Number)
  if (w<800 || h<500 || w*h>8000000) throw Error('Choose at least 800x500 and at most 8 million points.')
  const treeFile = join(dir,'et.json'), frame = join(dir,'et.png')
  const args = ['--app-daemon','--pane',pane,'--snap',frame,'--tree',treeFile,
                '--size',size,'--scale','2','--realtime','--fps','20','--at','1.5']
  // The standalone viewer initially selects the first workspace. Only navigate
  // its offscreen controls if the requested session lives in a different one.
  if (first !== target.workspace_id) {
    const script = join(dir,'select.json')
    fs.writeFileSync(script,JSON.stringify([
      {t:0.4,type:'tap',key:'workspace-'+target.workspace_id},
      {t:0.8,type:'tap',key:'session-'+pane}
    ]))
    args.push('--script',script)
  }
  const result = spawnSync(join(tools,'et-rune-capture'),args,{
    cwd:dir,timeout:20000,stdio:['ignore','ignore','pipe'],
    env:{HOME:process.env.HOME,PATH:'/usr/bin:/bin',TMPDIR:dir,PTYD_SOCKET_PATH:socket,ET_STATE_DIR:dir}
  })
  if (result.error) throw result.error
  if (result.status!==0) throw Error('The native Easy Terminal renderer failed. Check the pane and workspace.')
  const tree = JSON.parse(fs.readFileSync(treeFile,'utf8'))
  const selected = tree.elements.find(e=>e.key==='session-'+pane)
  const status = node(tree.accessibility,'terminal-status')
  const terminal = node(tree.accessibility,'terminal')
  if (!selected?.itemSelected || !status?.name?.includes('View only · Live.') || !terminal?.value?.trim())
    throw Error('The selected pane did not render live text. No screenshot saved.')
  if (options.expect && !terminal.value.includes(options.expect))
    throw Error('Expected terminal text is absent. No screenshot saved.')
  const after = await findPane(socket,pane)
  if (after.target.terminal_id!==target.terminal_id || after.target.workspace_id!==target.workspace_id ||
      fs.lstatSync(socket).ino!==st.ino) throw Error('Easy Terminal target changed during capture.')
  const info = {source:'easy-terminal-rune',pane,mode:'view-only',viewport:size,scale:2}
  const image = PNG.sync.read(fs.readFileSync(frame))
  if (image.width!==2*w || image.height!==2*h || tree.scale!==2) throw Error('Unexpected renderer scale.')
  if (options.workspace) return {...info,file:frame,scope:'workspace',expected:[2*w,2*h]}
  // Omit other sessions, workspace names and task details from the default image.
  const [x,y,width,height] = terminal.bounds.map(n=>Math.round(n*tree.scale))
  if (x<0 || y<0 || width<=0 || height<=0 || x+width>image.width || y+height>image.height)
    throw Error('Invalid terminal bounds.')
  const crop = new PNG({width,height})
  PNG.bitblt(image,crop,x,y,width,height,0,0)
  const file = join(dir,'pane.png')
  fs.writeFileSync(file,PNG.sync.write(crop))
  return {...info,file,scope:'pane',expected:[width,height]}
}
