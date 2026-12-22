import { createDatabase, readDatabaseConfig, setTester } from '../index.js';

// Usage: set-tester <email> on|off
// Testers may pick medium and high image quality in the app.
const [email, flag] = process.argv.slice(2);
if (!email || (flag !== 'on' && flag !== 'off')) throw new Error('Usage: set-tester <email> on|off');

const database = createDatabase(readDatabaseConfig());
try {
  const account = await database.query<{ id: string }>('SELECT id FROM accounts WHERE email = $1', [
    email.toLowerCase(),
  ]);
  const accountId = account.rows[0]?.id;
  if (!accountId) throw new Error(`No account with email ${email}.`);
  await setTester(database, accountId, flag === 'on');
  console.log(`${email} is ${flag === 'on' ? 'now' : 'no longer'} a tester.`);
} finally {
  await database.end();
}
