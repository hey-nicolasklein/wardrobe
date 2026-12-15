import type { Database } from './database.js';
import { checkDatabase } from './database.js';

export type DependencyHealth = {
  status: 'ready' | 'not-ready';
  database: 'up' | 'down';
};

export async function checkDependencies(database: Database): Promise<DependencyHealth> {
  const [databaseResult] = await Promise.allSettled([checkDatabase(database)]);
  return {
    status: databaseResult.status === 'fulfilled' ? 'ready' : 'not-ready',
    database: databaseResult.status === 'fulfilled' ? 'up' : 'down',
  };
}
