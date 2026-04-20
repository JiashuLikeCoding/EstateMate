alter table public.crm_email_logs
  add column if not exists provider_message_id text;

create index if not exists crm_email_logs_provider_message_id_idx
  on public.crm_email_logs(provider_message_id);
