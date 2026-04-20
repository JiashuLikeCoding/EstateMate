alter table public.crm_email_logs
  add column if not exists opened_at timestamptz;

create index if not exists crm_email_logs_opened_at_idx
  on public.crm_email_logs(opened_at desc);
