-- Drop CTG_PR_<n> clones older than 3 days (PRs whose close event was missed).
EXECUTE IMMEDIATE $$
DECLARE
    c CURSOR FOR
        SELECT database_name FROM INFORMATION_SCHEMA.DATABASES
        WHERE REGEXP_LIKE(database_name, 'CTG_PR_[0-9]+') AND created < DATEADD('day', -3, CURRENT_TIMESTAMP());
    dropped INTEGER DEFAULT 0;
BEGIN
    FOR r IN c DO
        EXECUTE IMMEDIATE 'DROP DATABASE IF EXISTS ' || r.database_name;
        dropped := dropped + 1;
    END FOR;
    RETURN dropped || ' stale PR environment(s) dropped';
END;
$$;
