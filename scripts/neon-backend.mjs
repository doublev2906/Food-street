import { spawnSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'

const migrate = process.argv[2] === 'migrate'
const env = { ...process.env }

if (migrate) {
  if (!env.DATABASE_URL_UNPOOLED) {
    console.error('DATABASE_URL_UNPOOLED is missing. Run neon deploy first.')
    process.exit(1)
  }
  env.DATABASE_URL = env.DATABASE_URL_UNPOOLED
  env.RUN_ORDER_SCHEDULER = 'false'
}

const result = spawnSync('mix', [migrate ? 'ecto.migrate' : 'phx.server'], {
  cwd: fileURLToPath(new URL('../backend/', import.meta.url)),
  env,
  stdio: 'inherit',
})

if (result.error) console.error(result.error.message)
process.exitCode = result.status ?? 1
