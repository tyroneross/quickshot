// Run with node --test scripts/test-capture.cjs after installing QuickShot and IBR.
const {test} = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const {join} = require('node:path')
const {execFile} = require('node:child_process')
const execute = require('node:util').promisify(execFile)
const cli = join(os.homedir(),'.local/bin/quickshot')
const {PNG} = require(require.resolve('pngjs',{paths:[fs.realpathSync(join(os.homedir(),'.local/share/quickshot/ibr'))]}))

function fixture(t) {
  const dir = fs.mkdtempSync(join(os.tmpdir(),'qs-accept-'))
  t.after(()=>fs.rmSync(dir,{recursive:true,force:true}))
  return dir
}
async function capture(dir,...args) {
  const {stdout} = await execute(cli,[...args,'--output',join(dir,'result.png')],{cwd:dir})
  const reply = JSON.parse(stdout)
  assert.ok(reply.ok)
  assert.equal(fs.statSync(reply.path).mode & 0o777,0o600)
  return reply
}
function frame(red) {
  const p = new PNG({width:2,height:1})
  p.data.set([red,2,3,255,5,6,7,255])
  return PNG.sync.write(p)
}
test('local web viewport renders a known pixel and refuses overwrite', async t=>{
  const dir = fixture(t)
  fs.writeFileSync(join(dir,'page.html'),'<body style="background:#124466;color:white">QuickShot</body>')
  const args = ['web','page.html','--viewport','320x200','--wait-for','body']
  const receipt = await capture(dir,...args)
  assert.equal(receipt.source,'ibr-headless-chrome')
  const bytes = fs.readFileSync(receipt.path)
  const png = PNG.sync.read(bytes)
  assert.deepEqual([png.width,png.height],[320,200])
  assert.deepEqual([...png.data.subarray(-4)],[18,68,102,255])
  await assert.rejects(capture(dir,...args),/File exists/)
  assert.deepEqual(fs.readFileSync(receipt.path),bytes)
})
test('reject invalid inputs and use no desktop fallback', async t=>{
  const dir = fixture(t)
  await assert.rejects(capture(dir,'web','javascript:alert(1)'),/HTTP/)
  await assert.rejects(capture(dir,'web','https://example.invalid','--viewport','0x800'),/viewport/)
  await assert.rejects(capture(dir,'app','webkit',dir),/ready.json/)
  await assert.rejects(capture(dir,'simulator','booted'),/UDID/)
  await assert.rejects(capture(dir,'window','123','0'),/WINDOW_ID/)
  assert.equal(fs.existsSync(join(dir,'result.png')),false)
})
test('a preview needs a distinct, matching reference', async t=>{
  const dir = fixture(t)
  fs.writeFileSync(join(dir,'frame.png'),frame(1))
  fs.writeFileSync(join(dir,'other.png'),frame(240))
  for (const ref of ['frame.png','other.png']) {
    await assert.rejects(capture(dir,'preview','frame.png',ref,'--size','2x1'))
    assert.equal(fs.existsSync(join(dir,'result.png')),false)
  }
})
for (const adapter of ['rune','webkit']) {
  for (const changing of [false,true]) {
    test(adapter+' bridge '+(changing?'rejects changing frames':'requires two matching frames'), async t=>{
      const dir = fixture(t)
      fs.writeFileSync(join(dir,'ready.json'),JSON.stringify({version:1,adapter,instance:'fixture'}))
      let count=0
      const timer = setInterval(()=>{
        const req = join(dir,'request.json')
        if (!fs.existsSync(req)) return
        const {id,instance,op} = JSON.parse(fs.readFileSync(req))
        fs.unlinkSync(req)
        assert.equal(op,'capture')
        assert.match(id,/^[0-9a-f]{32}$/)
        count++
        fs.writeFileSync(join(dir,id+'.png'),frame(changing?count:1))
        fs.writeFileSync(join(dir,'reply.tmp'),JSON.stringify({id,instance,result:{}}))
        fs.renameSync(join(dir,'reply.tmp'),join(dir,id+'.json'))
      },10)
      t.after(()=>clearInterval(timer))
      const result = capture(dir,'app',adapter,dir)
      if (changing) {
        await assert.rejects(result,/frames differ/)
        assert.equal(fs.existsSync(join(dir,'result.png')),false)
      } else {
        assert.equal((await result).matchingFrames,2)
      }
      assert.equal(count,2)
    })
  }
}

test('Easy Terminal requires an explicit, valid pane and owned socket', async t=>{
  const dir = fixture(t)
  await assert.rejects(capture(dir,'et','../pane','--socket',dir),/pane ID/)
  await assert.rejects(capture(dir,'et','pane-1','--socket','state.sock'),/absolute/)
  await assert.rejects(capture(dir,'et','pane-1','--socket',dir),/socket owned/)
  assert.equal(fs.existsSync(join(dir,'result.png')),false)
})

const {QUICKSHOT_TEST_ET_SOCKET:socket,QUICKSHOT_TEST_ET_PANE:pane,QUICKSHOT_TEST_ET_EXPECT:marker} = process.env
test('live Easy Terminal renders the selected pane and rejects stale text',
  {skip:!(socket && pane && marker)}, async t=>{
    const dir = fixture(t)
    const args = ['et',pane,'--socket',socket,'--viewport','1440x900']
    await assert.rejects(capture(dir,'et','missing-pane','--socket',socket),/live Easy Terminal pane/)
    await assert.rejects(capture(dir,...args,'--expect',marker+'-absent'),/Expected terminal text/)
    assert.equal(fs.existsSync(join(dir,'result.png')),false)
    const shot = await capture(dir,...args,'--expect',marker)
    assert.equal(shot.source,'easy-terminal-rune')
    assert.equal(shot.pane,pane)
    assert.equal(shot.mode,'view-only')
    assert.equal(shot.scope,'pane')
    const all = await capture(fixture(t),...args,'--expect',marker,'--workspace')
    assert.deepEqual([all.width,all.height,all.scope],[2880,1800,'workspace'])
    assert.ok(shot.width < all.width && shot.height < all.height)
  })
