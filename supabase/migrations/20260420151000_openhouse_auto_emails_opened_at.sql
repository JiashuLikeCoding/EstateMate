alter table public.openhouse_auto_emails
  add column if not exists opened_at timestamptz;

create index if not exists openhouse_auto_emails_opened_at_idx
  on public.openhouse_auto_emails(opened_at desc);
