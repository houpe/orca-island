// Real-spawn contract test for the Windows PowerShell+WPF pill helper (helper/island.ps1): the
// same JSON-Lines protocol island.swift/island.jxa.js speak. It runs with ISLAND_OFFSCREEN=1, like the
// Swift helper tests, so no window is shown; what the pill looks like is checked by hand.
import { spawn } from 'node:child_process'
import { test } from 'node:test'
import { strict as assert } from 'node:assert'
import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const script = resolve(import.meta.dirname, '..', 'helper', 'island.ps1')

test('ps helper: spawn, ready, ping/pong, upsert/remove, click, exit on stdin EOF', { skip: process.platform !== 'win32' || !existsSync(script) }, async () => {
  const p = spawn('powershell.exe', ['-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', script], { stdio: ['pipe', 'pipe', 'pipe'], windowsHide: true, env: { ...process.env, ISLAND_OFFSCREEN: '1' } })
  const lines: string[] = []
  let rest = '' // the tail of a line that was split across two chunks
  let err = ''
  p.stdout.setEncoding('utf8')
  p.stdout.on('data', (c: string) => {
    const parts = (rest + c).split('\n')
    rest = parts.pop() ?? ''
    for (const l of parts) if (l.trim()) lines.push(l.trim())
  })
  p.stderr.setEncoding('utf8')
  p.stderr.on('data', (c: string) => (err += c))
  // A helper that died early makes every write fail: keep that for the assertion's message, do not crash on it.
  p.stdin.on('error', (e) => (err += String(e)))
  /** Resolves once a line matches; rejects after `ms`. Either way it stops polling, so a failure cannot hang the run. */
  const wait = (pred: (l: string) => boolean, ms: number) =>
    new Promise<void>((res, rej) => {
      const iv = setInterval(() => {
        if (lines.some(pred)) done()
      }, 50)
      const t = setTimeout(() => done(new Error(`timeout after ${ms}ms; got: ${lines.join(' / ')}; stderr: ${err.slice(0, 300)}`)), ms)
      const done = (e?: Error) => {
        clearInterval(iv)
        clearTimeout(t)
        if (e) rej(e)
        else res()
      }
    })
  const send = (m: unknown) => {
    p.stdin.write(JSON.stringify({ v: 1, ...m }) + '\n')
  }
  try {
    // PowerShell + WPF cold start takes a second or two; the bridge allows 5s, the test is kinder.
    await wait((l) => l.includes('"type":"ready"') && l.includes('"impl":"ps"'), 20_000)
    const manifest = JSON.parse(readFileSync(resolve(import.meta.dirname, '..', 'orca-plugin.json'), 'utf8'))
    assert.equal(JSON.parse(lines.find((l) => l.includes('"type":"ready"'))!).version, manifest.version, 'ready.version comes from the manifest')
    send({ type: 'ping', seq: 7 })
    await wait((l) => l.includes('"type":"pong"') && l.includes('"seq":7'), 5_000)
    // A non-ASCII title also proves the UTF-8 stdin path decodes correctly; neither may report an error.
    send({ type: 'upsert', item: { id: 't1', title: '胶囊测试 Capsule', state: 'needs_you' } })
    send({ type: 'ping', seq: 8 })
    await wait((l) => l.includes('"type":"pong"') && l.includes('"seq":8'), 5_000) // lines are handled in order: the upsert has landed
    // A click reports the top row; off-screen (as here) it does not try to activate Orca.
    send({ type: 'debug_click' })
    await wait((l) => l.includes('"type":"clicked"') && l.includes('"id":"t1"'), 5_000)
    send({ type: 'remove', id: 't1' })
    send({ type: 'ping', seq: 9 })
    await wait((l) => l.includes('"type":"pong"') && l.includes('"seq":9'), 5_000)
    assert.deepEqual(lines.filter((l) => l.includes('"type":"error"')), [], 'the helper reported errors')
    // Closing stdin is the exit signal; the helper must leave by itself, with code 0.
    p.stdin.end()
    const code = await new Promise<number | null>((res) => {
      p.once('exit', res)
      setTimeout(() => res(null), 15_000).unref() // null: still alive, fails the assertion and gets killed below
    })
    assert.equal(code, 0, `exit code; stderr: ${err.slice(0, 300)}`)
  } finally {
    p.kill()
  }
})
