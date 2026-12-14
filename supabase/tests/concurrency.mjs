import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { once } from "node:events";
import { setTimeout as delay } from "node:timers/promises";

// Destructive fixtures are restricted to explicitly named, local lab databases.
const [psql, port, database] = process.argv.slice(2);
if (
  !psql ||
  !/^\d{1,5}$/.test(port ?? "") ||
  Number(port) > 65535 ||
  !/^eventrix_phase2_test[a-z0-9_]*$/.test(database ?? "")
) {
  throw new Error(
    "Usage: node concurrency.mjs <psql path> <loopback port> <eventrix_phase2_test...>",
  );
}
const args = [
  "-X",
  "-qAt",
  "-w",
  "-h",
  "127.0.0.1",
  "-p",
  port,
  "-U",
  "postgres",
  "-d",
  database,
  "-v",
  "ON_ERROR_STOP=1",
  "-v",
  "VERBOSITY=verbose",
];
const account = (number) => `00000000-0000-0000-0000-${String(number).padStart(12, "0")}`;
const event = (number) => `10000000-0000-0000-0000-${String(number).padStart(12, "0")}`;

function start(application, command) {
  const child = spawn(psql, command ? [...args, "-c", command] : args, {
    env: { ...process.env, PGAPPNAME: application },
    stdio: ["pipe", "pipe", "pipe"],
  });
  let output = "";
  let errors = "";
  child.stdout.on("data", (chunk) => {
    output += chunk;
  });
  child.stderr.on("data", (chunk) => {
    errors += chunk;
  });
  const result = once(child, "close").then(([code]) => ({ code, output: output.trim(), errors }));
  return { child, result, output: () => output };
}

async function sql(query) {
  const result = await start("eventrix_phase2_test_control", query).result;
  assert.equal(result.code, 0, result.errors);
  return result.output;
}

function actor(number, action, isolation = "") {
  return `BEGIN ${isolation}; SET LOCAL statement_timeout = '15s'; SET LOCAL ROLE authenticated;
    SET LOCAL request.jwt.claim.sub = '${account(number)}'; ${action};`;
}

async function until(condition, reason) {
  const deadline = Date.now() + 8_000;
  while (Date.now() < deadline) {
    if (await condition()) return;
    await delay(50);
  }
  throw new Error(reason);
}

async function race(label, leaderSql, contenderSql, expectedState) {
  const first = start("eventrix_phase2_test_first");
  let second;
  try {
    first.child.stdin.write(`${leaderSql}\n\\echo lock_held\n`);
    await until(
      () => first.output().includes("lock_held"),
      "First transaction did not acquire the lock",
    );
    second = start("eventrix_phase2_test_second", contenderSql + " COMMIT;");
    await until(
      async () =>
        (await sql(
          "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'eventrix_phase2_test_second' AND wait_event_type = 'Lock')",
        )) === "t",
      "Contending transaction did not wait on the held lock",
    );
    first.child.stdin.end("COMMIT;\n");
    const [winner, loser] = await Promise.all([first.result, second.result]);
    assert.equal(winner.code, 0, winner.errors);
    assert.notEqual(loser.code, 0, "Both concurrent requests succeeded");
    assert.match(loser.errors, new RegExp(`ERROR:\\s+${expectedState}:`));
    console.log(`PASS: ${label} (${expectedState})`);
  } finally {
    if (first.child.exitCode === null) first.child.kill();
    if (second && second.child.exitCode === null) second.child.kill();
  }
}

assert.equal(await sql("SELECT inet_server_addr() = '127.0.0.1'::inet"), "t");
const register = (number) => `SELECT public.register_individual_for_event('${event(number)}')`;
await race(
  "two accounts compete for the last seat",
  actor(5, register(4)),
  actor(6, register(4)),
  "23514",
);
assert.equal(
  await sql(`SELECT count(*) FROM public.registrations WHERE event_id = '${event(4)}'`),
  "1",
);

await race(
  "the same account cannot register twice",
  actor(5, register(7)),
  actor(5, register(7)),
  "23505",
);
assert.equal(
  await sql(`SELECT count(*) FROM public.registrations WHERE event_id = '${event(7)}'`),
  "1",
);

await race(
  "repeatable-read registration cannot use a stale snapshot",
  actor(6, register(7)),
  actor(7, register(7), "ISOLATION LEVEL REPEATABLE READ"),
  "40001",
);
assert.equal(
  await sql(`SELECT count(*) FROM public.registrations WHERE event_id = '${event(7)}'`),
  "2",
);

for (const number of [6, 7]) {
  await sql(
    actor(number, `SELECT public.create_event_team('${event(6)}', 'Race team ${number}')`) +
      " COMMIT;",
  );
}
const codes = (
  await sql(`SELECT invite_code FROM public.teams WHERE event_id = '${event(6)}' ORDER BY name`)
).split(/\r?\n/);
assert.equal(codes.length, 2);
for (const code of codes) assert.match(code, /^[A-F0-9]+$/);
const join = (code) => `SELECT public.join_event_team('${event(6)}','${code}')`;
await race(
  "one participant cannot join two teams for the same event",
  actor(5, join(codes[0])),
  actor(5, join(codes[1])),
  "23505",
);
assert.equal(
  await sql(`SELECT count(*) FROM public.team_members WHERE active_event_id = '${event(6)}'
  AND participant_id = '${account(5)}'`),
  "1",
);

const publish = `SELECT public.transition_event_status('${event(1)}','published')`;
await race(
  "concurrent publish requests cannot both transition the same draft",
  actor(2, publish),
  actor(2, publish),
  "23514",
);
assert.equal(await sql(`SELECT status FROM public.events WHERE id = '${event(1)}'`), "published");
