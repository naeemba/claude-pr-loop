// Self-check for workflows/pr-loop.js. Runs the real script with the
// workflow globals (args, agent, phase, log) stubbed, so it needs no forge, no
// network and no subagents.
//   node --test tests/pr-loop.test.js
//
// It lives outside workflows/ on purpose: install.sh copies that folder's files into
// ~/.claude/workflows, and a test file there would read as a workflow.
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const scriptPath = fileURLToPath(new URL('../workflows/pr-loop.js', import.meta.url))
// The workflow runner treats the file as an async function body: top-level
// `await` and `return` are allowed, and the globals arrive as parameters. Do
// the same here. `export` is only legal in a module, so drop it.
const scriptBody = readFileSync(scriptPath, 'utf8').replace(/^export const meta/m, 'const meta')
const AsyncFunction = Object.getPrototypeOf(async () => {}).constructor
const runScript = new AsyncFunction('args', 'agent', 'phase', 'log', scriptBody)

// `answers` maps an agent label to what that agent returns.
const runWith = async (args, answers) => {
  const calls = []
  const agent = async (prompt, options) => {
    calls.push({ label: options.label, prompt, options })
    if (!(options.label in answers)) throw new Error(`unexpected agent ${options.label}`)
    return answers[options.label]
  }
  const logs = []
  const result = await runScript(args, agent, () => {}, (line) => logs.push(line))
  return { result, calls, logs }
}

const cleanMerge = { summary: 'no conflict', hadConflicts: false, resolved: false, files: [], checks: '' }

const cleanReview = {
  summary: 'nothing to say',
  commentsPostedThisRound: 0,
  unresolvedCommentsRemaining: 0,
  remainingAtOrBelowFloor: [],
  blockedOnHuman: [],
}

const renameFinding = { threadId: 'T1', path: 'a.ts:1', severity: 'low', title: 'rename', outcome: 'addressed', sha: 'abc1234', reason: '' }
const typoRejection = {
  threadId: 'T2', path: 'b.ts:2', severity: 'nit', title: 'typo', outcome: 'rejected', sha: '', reason: 'the typo is the upstream API spelling',
}

const fixedRename = { summary: 'fixed', commitShas: [], pushed: true, findings: [renameFinding], needsAccess: [] }

const floorReview = { ...cleanReview, unresolvedCommentsRemaining: 1, remainingAtOrBelowFloor: ['a.ts:1 — [low] — rename'] }

test('an unresolved conflict stops the run before any review', async () => {
  const conflicts = {
    summary: 'both sides rewrote the same function',
    hadConflicts: true,
    resolved: false,
    files: ['src/a.ts — left open'],
    checks: '',
  }
  const { result, calls } = await runWith('13', { conflicts })
  assert.equal(result.status, 'conflicts-unresolved')
  assert.equal(result.rounds, 0)
  assert.deepEqual(result.conflicts, conflicts)
  assert.deepEqual(calls.map((call) => call.label), ['conflicts'])
})

test('a clean merge goes on to the review rounds', async () => {
  const { result, calls } = await runWith('13', { conflicts: cleanMerge, 'review-r1': cleanReview })
  assert.equal(result.status, 'converged')
  assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'review-r1'])
})

test('a PR the forge reports mergeable skips the conflicts agent', async () => {
  const { result, calls } = await runWith({ pr: '13', mergeable: 'MERGEABLE' }, { 'review-r1': cleanReview })
  assert.equal(result.status, 'converged')
  assert.deepEqual(calls.map((call) => call.label), ['review-r1'])
  assert.deepEqual(result.conflicts, { summary: 'forge reports mergeable', hadConflicts: false, resolved: false, files: [], checks: '' })
})

for (const mergeable of ['CONFLICTING', 'UNKNOWN', undefined]) {
  test(`mergeable ${mergeable ?? 'absent'} still runs the conflicts agent`, async () => {
    const { calls } = await runWith({ pr: '13', mergeable }, { conflicts: cleanMerge, 'review-r1': cleanReview })
    assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'review-r1'])
  })
}

test('a bare number as args is the PR number', async () => {
  const { result, calls } = await runWith(622, { conflicts: cleanMerge, 'review-r1': cleanReview })
  assert.equal(result.status, 'converged')
  for (const call of calls) assert.match(call.prompt, /with the argument "622"/)
})

test('the result keeps every commit but only a short line per agent', async () => {
  const longSummary = 'x'.repeat(5000)
  const review = {
    summary: longSummary,
    commentsPostedThisRound: 2,
    unresolvedCommentsRemaining: 2,
    remainingAtOrBelowFloor: ['a.ts:1 — [low] — rename', 'b.ts:2 — [nit] — typo'],
    blockedOnHuman: [],
  }
  const fix = {
    summary: longSummary,
    commitShas: ['abc1234', 'def5678'],
    pushed: true,
    findings: [renameFinding, typoRejection],
    needsAccess: [],
  }
  const check = { summary: longSummary, verdicts: [{ sha: 'abc1234', accepted: true, threads: [], reason: 'ok' }] }
  const { result } = await runWith('13', { conflicts: cleanMerge, 'review-r1': review, 'fix-r1': fix, 'final-check': check })
  assert.equal(result.status, 'floor-addressed')
  assert.deepEqual(result.commitShas, ['abc1234', 'def5678'])
  assert.deepEqual(result.history.map((entry) => entry.stage), ['review', 'fix', 'final-check'])
  assert.deepEqual(result.history[1], {
    round: 1,
    stage: 'fix',
    addressed: 1,
    rejected: 1,
    commits: 2,
    findings: ['a.ts:1 — [low] — rename — addressed in abc1234', 'b.ts:2 — [nit] — typo — rejected: the typo is the upstream API spelling'],
  })
  assert.ok(JSON.stringify(result).length < 2048)
})

test('a commit the check returns no verdict for is unverified, not accepted', async () => {
  const fix = { ...pushingFix, commitShas: ['abc1234', 'def5678'] }
  const check = {
    summary: 'checked',
    verdicts: [
      { sha: 'abc1234', accepted: true, threads: [], reason: 'ok' },
      { sha: 'abc1234', accepted: true, threads: [], reason: 'ok again' },
      { sha: '', accepted: true, threads: [], reason: 'no sha' },
      { sha: 'de', accepted: false, threads: [], reason: 'too short to name a commit' },
      { sha: '9999999', accepted: false, threads: [], reason: 'not from this round' },
    ],
  }
  const { result, calls } = await runWith('13', { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': fix, 'final-check': check })
  assert.deepEqual(result.finalCheck, { checked: ['abc1234', 'def5678'], rejected: [], unverified: ['def5678'] })
  assert.deepEqual(result.history.at(-1), { round: 1, stage: 'final-check', accepted: 1, rejected: 0, unverified: 1 })
  assert.ok(!calls.some((call) => call.label === 'final-revert'))
})

test('an agent error still reports the commits earlier rounds pushed', async () => {
  const review = { ...cleanReview, unresolvedCommentsRemaining: 1 }
  const fix = { summary: 'fixed', commitShas: ['abc1234'], pushed: true, findings: [renameFinding], needsAccess: [] }
  const { result } = await runWith('13', {
    conflicts: cleanMerge,
    'review-r1': review,
    'fix-r1': fix,
    're-review-r2': null,
    're-review-r2-retry': null,
    're-review-r2-retry2': null,
  })
  assert.equal(result.status, 'agent-error')
  assert.deepEqual(result.commitShas, ['abc1234'])
})

test('review rounds pin opus at high effort, fix and conflicts stay on the session', async () => {
  const { calls } = await runWith('13', { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': fixedRename })
  const byLabel = Object.fromEntries(calls.map((call) => [call.label, call.options]))
  assert.equal(byLabel['review-r1'].model, 'opus')
  assert.equal(byLabel['review-r1'].effort, 'high')
  for (const label of ['conflicts', 'fix-r1']) {
    assert.ok(!('model' in byLabel[label]), `${label} has a model`)
    assert.ok(!('effort' in byLabel[label]), `${label} has an effort`)
  }
})

test('a pinned fix model runs at low effort, a session review model drops both keys', async () => {
  const { calls } = await runWith(
    { pr: '13', fixModel: 'sonnet', reviewModel: null },
    { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': fixedRename },
  )
  const byLabel = Object.fromEntries(calls.map((call) => [call.label, call.options]))
  assert.equal(byLabel['fix-r1'].model, 'sonnet')
  assert.equal(byLabel['fix-r1'].effort, 'low')
  assert.ok(!('model' in byLabel['review-r1']))
  assert.ok(!('effort' in byLabel['review-r1']))
})

test('an unknown model name is rejected before any agent runs', async () => {
  await assert.rejects(runWith({ pr: '13', fixModel: 'gpt' }, {}), /fixModel must be/)
})

test('model moves every stage, and a per-stage argument still beats it', async () => {
  const answers = { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': fixedRename }
  const modelsOf = async (args) => {
    const { calls } = await runWith({ pr: '13', ...args }, answers)
    return Object.fromEntries(calls.map((call) => [call.label, call.options.model]))
  }
  assert.deepEqual(await modelsOf({ model: 'fable' }), { conflicts: 'fable', 'review-r1': 'fable', 'fix-r1': 'fable' })
  assert.deepEqual(
    await modelsOf({ model: 'fable', reviewModel: 'opus', conflictsModel: null }),
    { conflicts: undefined, 'review-r1': 'opus', 'fix-r1': 'fable' },
  )
  assert.deepEqual(await modelsOf({ model: null }), { conflicts: undefined, 'review-r1': undefined, 'fix-r1': undefined })
})

test('an unknown model is rejected even when every stage overrides it', async () => {
  await assert.rejects(
    runWith({ pr: '13', model: 'gpt', reviewModel: 'opus', fixModel: 'opus', conflictsModel: 'opus' }, {}),
    /model must be/,
  )
})

test('the log names the model a round asked for, not one it claims ran', async () => {
  const { logs } = await runWith('13', { conflicts: cleanMerge, 'review-r1': cleanReview })
  assert.ok(logs.includes('conflicts: asked: model=session effort=session'), logs.join('\n'))
  assert.ok(logs.includes('review-r1: asked: model=opus effort=high'), logs.join('\n'))
})

test('a conflict step that never answers still lets the rounds run', async () => {
  const { result, calls } = await runWith('13', {
    conflicts: null,
    'conflicts-retry': null,
    'conflicts-retry2': null,
    'review-r1': cleanReview,
  })
  assert.equal(result.status, 'converged')
  assert.equal(result.conflicts, null)
  assert.ok(calls.some((call) => call.label === 'review-r1'))
})

const pushingFix = {
  summary: 'fixed',
  commitShas: ['abc1234'],
  pushed: true,
  findings: [renameFinding],
  needsAccess: [],
}
const verdict = (accepted) => ({
  summary: 'checked',
  verdicts: [{ sha: 'abc1234', accepted, threads: ['T1 — a.ts:1 — abc1234 — rename'], reason: accepted ? 'fine' : 'breaks the import' }],
})
const cleanRevert = { summary: 'reverted', revertShas: ['fff0000'], notReverted: [], pushed: true }

test('a final check that accepts ends the run as before, with no revert', async () => {
  const { result, calls } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(true),
  })
  assert.equal(result.status, 'floor-addressed')
  assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'review-r1', 'fix-r1', 'final-check'])
  assert.match(calls[3].prompt, /abc1234/)
  assert.match(calls[3].prompt, /T1 — a\.ts:1/)
  assert.deepEqual(result.blockedOnHuman, [])
})

test('only fix and revert rounds get the Skill tool, unless reviewSkills gives it back', async () => {
  const answers = {
    conflicts: cleanMerge, 'review-r1': floorReview, 're-review-r1': floorReview,
    'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': cleanRevert,
  }
  // A plain run and a startAt: rereview run, so both review-r1 and re-review-r1 show.
  const callsOf = async (args) => {
    const labelled = []
    for (const startAt of [undefined, 'rereview']) labelled.push(...(await runWith({ pr: '13', startAt, ...args }, answers)).calls)
    return Object.fromEntries(labelled.map((call) => [call.label, call]))
  }
  const skillless = ['conflicts', 'review-r1', 're-review-r1', 'final-check']
  const plain = await callsOf({})
  for (const label of skillless) assert.deepEqual(plain[label].options.disallowedTools, ['Skill'], label)
  for (const label of ['fix-r1', 'final-revert']) assert.ok(!('disallowedTools' in plain[label].options), label)
  for (const label of ['conflicts', 'review-r1', 're-review-r1']) assert.doesNotMatch(plain[label].prompt, /Skill tool and follow/, label)
  assert.match(plain['fix-r1'].prompt, /Skill tool and follow/)

  const withSkills = await callsOf({ reviewSkills: true })
  for (const label of skillless) assert.ok(!('disallowedTools' in withSkills[label].options), label)
  assert.match(withSkills['review-r1'].prompt, /Skill tool and follow/)
  await assert.rejects(runWith({ pr: '13', reviewSkills: 'yes' }, {}), /reviewSkills must be/)
})

test('a rejected commit is reverted, handed to a person, and starts no new round', async () => {
  const { result, calls } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': cleanRevert,
  })
  assert.equal(result.status, 'floor-addressed')
  assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'review-r1', 'fix-r1', 'final-check', 'final-revert'])
  assert.match(calls[4].prompt, /git revert --no-edit/)
  assert.match(calls[4].prompt, /unresolveReviewThread/)
  assert.deepEqual(result.commitShas, ['abc1234', 'fff0000'])
  assert.equal(result.blockedOnHuman.length, 1)
  assert.match(result.blockedOnHuman[0], /^T1 — a\.ts:1 .*rejected by the final check, reverted — breaks the import$/)
  assert.deepEqual(result.finalCheck, { checked: ['abc1234'], rejected: ['abc1234'], unverified: [], reverted: ['fff0000'], notReverted: [] })
  assert.ok(JSON.stringify(result).length < 2048)
})

test('every round that runs the checks is given the job-queue form that waits', async () => {
  const { calls } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': cleanRevert,
  })
  const waitingForm = /job run --wait -- '<command>'/
  for (const label of ['conflicts', 'fix-r1', 'final-check', 'final-revert']) {
    assert.match(calls.find((call) => call.label === label).prompt, waitingForm, label)
  }
  assert.doesNotMatch(calls.find((call) => call.label === 'review-r1').prompt, waitingForm)
})

test('a revert that was committed but never pushed counts as nothing reverted', async () => {
  const revert = { ...cleanRevert, pushed: false }
  const { result } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': revert,
  })
  assert.deepEqual(result.commitShas, ['abc1234'])
  assert.match(result.blockedOnHuman[0], /NOT reverted, still on the branch/)
  assert.deepEqual(result.finalCheck.reverted, [])
  assert.deepEqual(result.finalCheck.notReverted, ['abc1234'])
})

test('a final check agent that fails leaves the commits unverified and the run as it was', async () => {
  const { result } = await runWith('13', { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix })
  assert.equal(result.status, 'floor-addressed')
  assert.equal(result.finalCheck.verdicts, null)
  assert.deepEqual(result.blockedOnHuman, [])
  assert.ok(!result.history.some((entry) => entry.stage === 'final-check'))
})

test('a revert agent that fails reports the rejected commit as still on the branch', async () => {
  const { result } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false),
  })
  assert.match(result.blockedOnHuman[0], /NOT reverted, still on the branch/)
  assert.deepEqual(result.commitShas, ['abc1234'])
})

test('a revert that could not land says the commit is still on the branch', async () => {
  const revert = { summary: 'conflict', revertShas: [], notReverted: [{ sha: 'abc1234', reason: 'later commit depends on it' }], pushed: false }
  const { result } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': revert,
  })
  assert.match(result.blockedOnHuman[0], /NOT reverted, still on the branch/)
})

test('a last round that pushed nothing skips the final check', async () => {
  const { result, calls } = await runWith('13', {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': { ...pushingFix, commitShas: [], pushed: false },
  })
  assert.equal(result.status, 'floor-addressed')
  assert.equal(result.finalCheck, null)
  assert.ok(!calls.some((call) => call.label === 'final-check'))
})

test('stopping at maxRounds after a pushing fix still runs the final check', async () => {
  const review = { ...cleanReview, unresolvedCommentsRemaining: 1 }
  const { result, calls } = await runWith({ pr: '13', maxRounds: 1 }, {
    conflicts: cleanMerge, 'review-r1': review, 'fix-r1': pushingFix, 'final-check': verdict(true),
  })
  assert.equal(result.status, 'max-rounds-hit')
  assert.equal(calls.at(-1).label, 'final-check')
  assert.match(calls.find((call) => call.label === 'fix-r1').prompt, /one commit per thread/)
})

test('a fix round before the last one is not told it is last', async () => {
  const review = { ...cleanReview, unresolvedCommentsRemaining: 1 }
  const { calls } = await runWith({ pr: '13', maxRounds: 2 }, {
    conflicts: cleanMerge, 'review-r1': review, 'fix-r1': pushingFix, 're-review-r2': cleanReview,
  })
  assert.doesNotMatch(calls.find((call) => call.label === 'fix-r1').prompt, /LAST round/)
  assert.match(calls.find((call) => call.label === 'fix-r1').prompt, /job run --wait/)
})

test('on GitLab the revert reopens threads through the discussions API', async () => {
  const { calls } = await runWith({ pr: '7', forge: 'gitlab' }, {
    conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': cleanRevert,
  })
  const revertCall = calls.find((call) => call.label === 'final-revert')
  assert.match(revertCall.prompt, /merge_requests\/7\/discussions\/<thread id>" -f resolved=false/)
  assert.match(revertCall.prompt, /mr-address\.md/)
  assert.match(calls.find((call) => call.label === 'final-check').prompt, /merge request !7/)
})

test('extraRules reach every agent, retries included', async () => {
  const rules = 'Review only git diff origin/base...HEAD. Never rebase.'
  const { calls } = await runWith({ pr: '13', extraRules: rules }, {
    conflicts: null,
    'conflicts-retry': cleanMerge,
    'review-r1': floorReview,
    'fix-r1': pushingFix,
    'final-check': verdict(false),
    'final-revert': cleanRevert,
  })
  assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'conflicts-retry', 'review-r1', 'fix-r1', 'final-check', 'final-revert'])
  for (const call of calls) assert.match(call.prompt, new RegExp(`RULES FOR THIS RUN[^\\n]*\\n${rules.replaceAll('.', '\\.')}`), call.label)
})

test('no extraRules leaves the prompts without a rules block', async () => {
  const { calls } = await runWith('13', { conflicts: cleanMerge, 'review-r1': cleanReview })
  for (const call of calls) assert.doesNotMatch(call.prompt, /RULES FOR THIS RUN/)
})

test('extraRules that are not a string are rejected before any agent runs', async () => {
  await assert.rejects(runWith({ pr: '13', extraRules: ['no rebase'] }, {}), /extraRules must be a string/)
})

test('every agent takes its model from reviewModel, fixModel and conflictsModel', async () => {
  const { calls } = await runWith(
    { pr: '13', reviewModel: 'fable', fixModel: 'claude-sonnet-5-5', conflictsModel: 'haiku' },
    { conflicts: cleanMerge, 'review-r1': floorReview, 'fix-r1': pushingFix, 'final-check': verdict(false), 'final-revert': cleanRevert },
  )
  const modelByLabel = Object.fromEntries(calls.map((call) => [call.label, call.options.model]))
  assert.deepEqual(modelByLabel, {
    conflicts: 'haiku',
    'review-r1': 'fable',
    'fix-r1': 'claude-sonnet-5-5',
    'final-check': 'fable',
    'final-revert': 'claude-sonnet-5-5',
  })
})

test('every fix round lists its findings, clipped, and an empty list is no progress', async () => {
  const review = { ...cleanReview, unresolvedCommentsRemaining: 2 }
  const longRejection = { ...typoRejection, title: 't'.repeat(500), reason: 'r'.repeat(500) }
  const deepPath = 'apps/web/src/features/reminders/components/reminder-form-dialog.tsx:142'
  const { result } = await runWith('13', {
    conflicts: cleanMerge,
    'review-r1': review,
    'fix-r1': { ...pushingFix, findings: [renameFinding, longRejection, { ...renameFinding, path: deepPath }] },
    're-review-r2': review,
    'fix-r2': { ...pushingFix, commitShas: [], pushed: false, findings: [] },
  })
  assert.equal(result.status, 'no-progress')
  const fixes = result.history.filter((entry) => entry.stage === 'fix')
  assert.deepEqual(fixes.map((entry) => [entry.round, entry.addressed, entry.rejected]), [[1, 2, 1], [2, 0, 0]])
  assert.match(fixes[0].findings[1], /^b\.ts:2 — \[nit\] — t{59}… — rejected: r{99}…$/)
  assert.ok(fixes[0].findings[2].startsWith('…/features/reminders/components/reminder-form-dialog.tsx:142 — '))
  assert.deepEqual(fixes[1].findings, [])
})

const keyThread = { threadId: 'T9', path: 'tech_news.py:76', access: 'needs OPENROUTER_API_KEY to run python3 probe.py main HEAD' }
const keyLine = 'T9 — tech_news.py:76 — waiting on a person: needs OPENROUTER_API_KEY to run python3 probe.py main HEAD'

test('a thread the fixer cannot reach is waiting on a person from the next re-review on', async () => {
  // PR #11: a [medium] thread needed an API key, so it held the loop above the floor for four rounds.
  const review = { ...cleanReview, unresolvedCommentsRemaining: 3 }
  const rereview = {
    ...cleanReview,
    unresolvedCommentsRemaining: 2,
    remainingAtOrBelowFloor: ['b.ts:2 — [low] — rewrap'],
    blockedOnHuman: [keyLine],
  }
  const { result, calls } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': review,
    'fix-r1': { ...pushingFix, needsAccess: [keyThread] },
    're-review-r2': rereview,
    'fix-r2': { ...pushingFix, commitShas: ['def5678'], needsAccess: [keyThread] },
    'final-check': { summary: 'ok', verdicts: [{ sha: 'def5678', accepted: true, threads: [], reason: 'ok' }] },
  })
  assert.doesNotMatch(calls.find((call) => call.label === 'review-r1').prompt, /wait on a person/)
  const rereviewPrompt = calls.find((call) => call.label === 're-review-r2').prompt
  assert.ok(rereviewPrompt.includes(`- ${keyLine}`))
  assert.equal(result.status, 'floor-addressed')
  assert.equal(result.rounds, 2)
  assert.deepEqual(result.blockedOnHuman, [keyLine])
})

test('a fix round left with only threads it cannot reach stops the loop instead of re-reviewing', async () => {
  const review = { ...cleanReview, unresolvedCommentsRemaining: 1 }
  const { result, calls } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': review,
    'fix-r1': { ...pushingFix, commitShas: [], pushed: false, findings: [], needsAccess: [keyThread] },
  })
  assert.equal(result.status, 'waiting-on-person')
  assert.deepEqual(calls.map((call) => call.label), ['conflicts', 'review-r1', 'fix-r1'])
  assert.deepEqual(result.blockedOnHuman, [keyLine])
})

test('an access thread among other open threads is no progress, not waiting on a person', async () => {
  // A disputed thread the fixer will not re-argue is still open: the run must not read as "only waiting on a key".
  const review = { ...cleanReview, unresolvedCommentsRemaining: 2 }
  const { result } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': review,
    'fix-r1': { ...pushingFix, commitShas: [], pushed: false, findings: [], needsAccess: [keyThread] },
  })
  assert.equal(result.status, 'no-progress')
  assert.deepEqual(result.blockedOnHuman, [keyLine])
})

test('a thread a later round fixes after all stops waiting on a person', async () => {
  const keyFix = { ...renameFinding, threadId: 'T9', path: 'tech_news.py:76', sha: 'def5678' }
  const { result, calls } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': { ...cleanReview, unresolvedCommentsRemaining: 3 },
    'fix-r1': { ...pushingFix, needsAccess: [keyThread] },
    're-review-r2': { ...cleanReview, unresolvedCommentsRemaining: 2, blockedOnHuman: [keyLine] },
    'fix-r2': { ...pushingFix, commitShas: ['def5678'], findings: [keyFix] },
    're-review-r3': cleanReview,
  })
  assert.ok(calls.find((call) => call.label === 're-review-r2').prompt.includes('T9'))
  assert.ok(!calls.find((call) => call.label === 're-review-r3').prompt.includes('T9'))
  assert.equal(result.status, 'converged')
  assert.deepEqual(result.blockedOnHuman, [])
})

test('an access thread the reviewer rephrased without its id is listed once', async () => {
  const rephrased = 'tech_news.py:76 — reviewer — needs an API key'
  const { result } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': { ...cleanReview, unresolvedCommentsRemaining: 3 },
    'fix-r1': { ...pushingFix, needsAccess: [keyThread] },
    're-review-r2': { ...floorReview, unresolvedCommentsRemaining: 2, blockedOnHuman: [rephrased] },
    'fix-r2': { ...pushingFix, commitShas: ['def5678'], needsAccess: [keyThread] },
    'final-check': { summary: 'ok', verdicts: [{ sha: 'def5678', accepted: true, threads: [], reason: 'ok' }] },
  })
  assert.equal(result.status, 'floor-addressed')
  assert.deepEqual(result.blockedOnHuman, [rephrased])
})

test('a person\'s thread whose line number starts with the same digits is a different thread', async () => {
  const aliceLine = 'tech_news.py:76 — alice — waiting on her answer about the cache'
  const shortThread = { ...keyThread, path: 'tech_news.py:7', access: 'needs OPENROUTER_API_KEY' }
  const { result } = await runWith('11', {
    conflicts: cleanMerge,
    'review-r1': { ...cleanReview, unresolvedCommentsRemaining: 2, blockedOnHuman: [aliceLine] },
    'fix-r1': { ...pushingFix, commitShas: [], pushed: false, findings: [], needsAccess: [shortThread] },
  })
  assert.equal(result.status, 'waiting-on-person')
  assert.deepEqual(result.blockedOnHuman, [aliceLine, 'T9 — tech_news.py:7 — waiting on a person: needs OPENROUTER_API_KEY'])
})
