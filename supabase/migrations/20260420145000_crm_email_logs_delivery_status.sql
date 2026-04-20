alter table public.crm_email_logs
  add column if not exists delivery_status text,
  add column if not exists error_message text;

create index if not exists crm_email_logs_delivery_status_idx
  on public.crm_email_logs(delivery_status);
