ALTER ROLE authenticator SET pgrst.db_schemas = 'public,api';
NOTIFY pgrst, 'reload config';
