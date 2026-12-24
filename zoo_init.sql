--
-- PostgreSQL database dump
--

\restrict BaHyyg8R5uwfg0aifCRPAlNsQMdrigl69oe3sB1KAGZ4fTnYiA0QkWAncSauh0S

-- Dumped from database version 18.6
-- Dumped by pg_dump version 18.6

-- Started on 2026-12-11 14:01:03

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 6 (class 2615 OID 33452)
-- Name: app; Type: SCHEMA; Schema: -; Owner: app_owner
--

CREATE SCHEMA app;


ALTER SCHEMA app OWNER TO app_owner;

--
-- TOC entry 5 (class 2615 OID 33454)
-- Name: audit; Type: SCHEMA; Schema: -; Owner: app_owner
--

CREATE SCHEMA audit;


ALTER SCHEMA audit OWNER TO app_owner;

--
-- TOC entry 10 (class 2615 OID 33453)
-- Name: ref; Type: SCHEMA; Schema: -; Owner: app_owner
--

CREATE SCHEMA ref;


ALTER SCHEMA ref OWNER TO app_owner;

--
-- TOC entry 7 (class 2615 OID 33921)
-- Name: security; Type: SCHEMA; Schema: -; Owner: postgres
--

CREATE SCHEMA security;


ALTER SCHEMA security OWNER TO postgres;

--
-- TOC entry 9 (class 2615 OID 33455)
-- Name: stg; Type: SCHEMA; Schema: -; Owner: app_owner
--

CREATE SCHEMA stg;


ALTER SCHEMA stg OWNER TO app_owner;

--
-- TOC entry 277 (class 1255 OID 33815)
-- Name: check_ticket_price_trigger(); Type: FUNCTION; Schema: app; Owner: app_owner
--

CREATE FUNCTION app.check_ticket_price_trigger() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    IF NEW.ticket_type = 'child' AND NEW.price > 500 THEN
        RAISE EXCEPTION 'Триггер: Детский билет не может стоить больше 500.';
    END IF;
    IF NEW.ticket_type = 'standard' AND NEW.price < 1 THEN
        RAISE EXCEPTION 'Триггер: Стандартный билет должен стоить от 1 руб.';
    END IF;
    IF NEW.ticket_type = 'vip' AND NEW.price < 1000 THEN
        RAISE EXCEPTION 'Триггер: VIP-билет должен стоить от 1000.';
    END IF;
    RETURN NEW;
END;
$$;


ALTER FUNCTION app.check_ticket_price_trigger() OWNER TO app_owner;

--
-- TOC entry 285 (class 1255 OID 34046)
-- Name: request_temp_privilege(text, integer); Type: FUNCTION; Schema: app; Owner: zoo_jit_owner
--

CREATE FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) RETURNS timestamp with time zone
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    r NAME := COALESCE(
        NULLIF(current_setting('role'), 'none'),
        session_user
    )::NAME;
    t TIMESTAMPTZ := clock_timestamp();
    e TIMESTAMPTZ;
    s TIMESTAMPTZ;
BEGIN
    IF r <> 'app_writer'
       OR operation_name IS DISTINCT FROM 'delete_animal'
    THEN
        RAISE EXCEPTION 'Operation not permitted'
        USING ERRCODE = '42501';
    END IF;
    IF duration_min IS NULL
       OR duration_min NOT BETWEEN 1 AND 15
    THEN
        RAISE EXCEPTION
        'Duration must be 1..15 minutes';
    END IF;
    e := t + make_interval(mins => duration_min);
    SELECT backend_start INTO STRICT s
    FROM pg_stat_activity
    WHERE pid = pg_backend_pid();
    INSERT INTO audit.temp_access_log (
        request_time,
        caller_role,
        login_role,
        operation,
        expires_at,
        backend_pid,
        backend_start
    )
    VALUES (
        t,
        r,
        session_user,
        operation_name,
        e,
        pg_backend_pid(),
        s
    );
    PERFORM set_config(
        'app.temp_privilege_until',
        e::TEXT,
        false
    );
    RETURN e;
END;
$$;


ALTER FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) OWNER TO zoo_jit_owner;

--
-- TOC entry 276 (class 1255 OID 33813)
-- Name: safe_add_diet(integer, integer, numeric); Type: FUNCTION; Schema: app; Owner: app_owner
--

CREATE FUNCTION app.safe_add_diet(p_animal_id integer, p_product_id integer, p_quantity numeric) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'audit'
    AS $$
DECLARE
    v_params JSONB := jsonb_build_object(
        'animal_id', p_animal_id,
        'product_id', p_product_id,
        'quantity', p_quantity
    );
BEGIN
    BEGIN
        IF p_quantity IS NULL OR p_quantity <= 0 THEN
            RAISE EXCEPTION 'Количество должно быть больше нуля.';
        END IF;

        INSERT INTO app.diets (
            animal_id,
            product_id,
            quantity,
            frequency
        )
        VALUES (
            p_animal_id,
            p_product_id,
            p_quantity,
            '1 раз в день'
        );

    EXCEPTION WHEN OTHERS THEN
        INSERT INTO audit.function_calls (
            function_name,
            caller_role,
            input_params,
            success
        )
        VALUES (
            'safe_add_diet',
            session_user,
            v_params,
            false
        );

        RETURN 'Ошибка: ' || SQLERRM;
    END;

    INSERT INTO audit.function_calls (
        function_name,
        caller_role,
        input_params,
        success
    )
    VALUES (
        'safe_add_diet',
        session_user,
        v_params,
        true
    );

    RETURN 'Успех: Рацион добавлен.';
END;
$$;


ALTER FUNCTION app.safe_add_diet(p_animal_id integer, p_product_id integer, p_quantity numeric) OWNER TO app_owner;

--
-- TOC entry 278 (class 1255 OID 33811)
-- Name: safe_sell_ticket(integer, numeric, character varying); Type: FUNCTION; Schema: app; Owner: app_owner
--

CREATE FUNCTION app.safe_sell_ticket(p_visitor_id integer, p_price numeric, p_type character varying) RETURNS integer
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'audit'
    AS $$
DECLARE
    v_ticket_id integer;
    v_params JSONB := jsonb_build_object(
        'visitor_id', p_visitor_id,
        'price', p_price,
        'type', p_type
    );
BEGIN
    BEGIN
        IF NOT EXISTS (
            SELECT 1
            FROM app.visitors
            WHERE visitor_id = p_visitor_id
        ) THEN
            RAISE EXCEPTION 'Посетитель с ID % не найден.', p_visitor_id;
        END IF;

        IF p_type = 'vip' AND p_price < 1000 THEN
            RAISE EXCEPTION 'VIP-билет не может стоить меньше 1000 руб.';
        END IF;

        IF p_price < 0 THEN
            RAISE EXCEPTION 'Цена не может быть отрицательной.';
        END IF;

        INSERT INTO app.tickets (
            visitor_id,
            visit_date,
            price,
            ticket_type
        )
        VALUES (
            p_visitor_id,
            CURRENT_DATE,
            p_price,
            p_type
        )
        RETURNING ticket_id INTO v_ticket_id;

    EXCEPTION WHEN OTHERS THEN
        INSERT INTO audit.function_calls (
            function_name,
            caller_role,
            input_params,
            success
        )
        VALUES (
            'safe_sell_ticket',
            session_user,
            v_params,
            false
        );

        RETURN -1;
    END;

    INSERT INTO audit.function_calls (
        function_name,
        caller_role,
        input_params,
        success
    )
    VALUES (
        'safe_sell_ticket',
        session_user,
        v_params,
        true
    );

    RETURN v_ticket_id;
END;
$$;


ALTER FUNCTION app.safe_sell_ticket(p_visitor_id integer, p_price numeric, p_type character varying) OWNER TO app_owner;

--
-- TOC entry 279 (class 1255 OID 33812)
-- Name: safe_update_animal_health(integer, character varying); Type: FUNCTION; Schema: app; Owner: app_owner
--

CREATE FUNCTION app.safe_update_animal_health(p_animal_id integer, p_new_status character varying) RETURNS text
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'app', 'public', 'audit'
    AS $$
DECLARE
    v_params JSONB := jsonb_build_object(
        'animal_id', p_animal_id,
        'new_status', p_new_status
    );
BEGIN
    BEGIN
        IF p_new_status IS NULL OR
           p_new_status NOT IN (
               'healthy',
               'observation',
               'sick',
               'quarantine',
               'recovering'
           ) THEN
            RAISE EXCEPTION 'Недопустимый статус здоровья: %.', p_new_status;
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM app.animals
            WHERE animal_id = p_animal_id
        ) THEN
            RAISE EXCEPTION 'Животное с ID % не найдено.', p_animal_id;
        END IF;

        UPDATE app.animals
        SET health_status = p_new_status
        WHERE animal_id = p_animal_id;

    EXCEPTION WHEN OTHERS THEN
        INSERT INTO audit.function_calls (
            function_name,
            caller_role,
            input_params,
            success
        )
        VALUES (
            'safe_update_animal_health',
            session_user,
            v_params,
            false
        );

        RETURN 'Ошибка: ' || SQLERRM;
    END;

    INSERT INTO audit.function_calls (
        function_name,
        caller_role,
        input_params,
        success
    )
    VALUES (
        'safe_update_animal_health',
        session_user,
        v_params,
        true
    );

    RETURN 'Успех: Статус животного ' || p_animal_id || ' изменен.';
END;
$$;


ALTER FUNCTION app.safe_update_animal_health(p_animal_id integer, p_new_status character varying) OWNER TO app_owner;

--
-- TOC entry 283 (class 1255 OID 34026)
-- Name: backup_audit_logs(integer); Type: FUNCTION; Schema: audit; Owner: postgres
--

CREATE FUNCTION audit.backup_audit_logs(days_interval integer) RETURNS bigint
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit'
    AS $$
DECLARE
    v_moved_count BIGINT;
BEGIN
    IF days_interval IS NULL
       OR days_interval <= 0 THEN
        RAISE EXCEPTION
            'Количество дней должно быть больше нуля';
    END IF;
    WITH moved_rows AS (
        DELETE FROM audit.row_change_log
        WHERE change_time <
            CURRENT_TIMESTAMP
            - make_interval(days => days_interval)
        RETURNING
            log_id,
            change_time,
            login_role,
            actor_role,
            table_schema,
            table_name,
            operation,
            row_id,
            segment_id,
            old_data,
            new_data
    )
    INSERT INTO audit.row_change_log_archive (
        log_id,
        change_time,
        login_role,
        actor_role,
        table_schema,
        table_name,
        operation,
        row_id,
        segment_id,
        old_data,
        new_data
    )
    SELECT
        log_id,
        change_time,
        login_role,
        actor_role,
        table_schema,
        table_name,
        operation,
        row_id,
        segment_id,
        old_data,
        new_data
    FROM moved_rows;
    GET DIAGNOSTICS v_moved_count = ROW_COUNT;
    RETURN v_moved_count;
END;
$$;


ALTER FUNCTION audit.backup_audit_logs(days_interval integer) OWNER TO postgres;

--
-- TOC entry 263 (class 1255 OID 33697)
-- Name: log_connection(); Type: FUNCTION; Schema: audit; Owner: postgres
--

CREATE FUNCTION audit.log_connection() RETURNS event_trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'audit, pg_catalog'
    AS $$
BEGIN
    INSERT INTO audit.login_log(username, client_ip)
    VALUES (session_user, inet_client_addr());
END;
$$;


ALTER FUNCTION audit.log_connection() OWNER TO postgres;

--
-- TOC entry 282 (class 1255 OID 34003)
-- Name: log_row_change(); Type: FUNCTION; Schema: audit; Owner: postgres
--

CREATE FUNCTION audit.log_row_change() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'audit'
    AS $$
DECLARE
    v_actor_role TEXT;
    v_row_id INTEGER;
    v_segment_id INTEGER;
    v_old_data JSONB;
    v_new_data JSONB;
BEGIN
    v_actor_role := current_setting('role');

    IF v_actor_role = 'none' THEN
        v_actor_role := session_user;
    END IF;

    CASE TG_TABLE_NAME
        WHEN 'animals' THEN
            v_row_id := OLD.animal_id;

        WHEN 'employees' THEN
            v_row_id := OLD.employee_id;

        WHEN 'veterinary_records' THEN
            v_row_id := OLD.record_id;
    END CASE;

    v_segment_id := OLD.segment_id;

    v_old_data := audit.mask_row_data(
        TG_TABLE_NAME,
        to_jsonb(OLD)
    );

    IF TG_OP = 'UPDATE' THEN
        v_new_data := audit.mask_row_data(
            TG_TABLE_NAME,
            to_jsonb(NEW)
        );
    ELSE
        v_new_data := NULL;
    END IF;

    INSERT INTO audit.row_change_log (
        login_role,
        actor_role,
        table_schema,
        table_name,
        operation,
        row_id,
        segment_id,
        old_data,
        new_data
    )
    VALUES (
        session_user,
        v_actor_role,
        TG_TABLE_SCHEMA,
        TG_TABLE_NAME,
        TG_OP,
        v_row_id,
        v_segment_id,
        v_old_data,
        v_new_data
    );

    RETURN NULL;
END;
$$;


ALTER FUNCTION audit.log_row_change() OWNER TO postgres;

--
-- TOC entry 281 (class 1255 OID 34002)
-- Name: mask_row_data(text, jsonb); Type: FUNCTION; Schema: audit; Owner: postgres
--

CREATE FUNCTION audit.mask_row_data(p_table_name text, p_data jsonb) RETURNS jsonb
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog'
    AS $$
DECLARE
    v_field TEXT;
    v_fields TEXT[];
BEGIN
    IF p_data IS NULL THEN
        RETURN NULL;
    END IF;
    CASE p_table_name
        WHEN 'animals' THEN
            v_fields := ARRAY[
                'health_status',
                'origin'
            ];
        WHEN 'employees' THEN
            v_fields := ARRAY[
                'first_name',
                'last_name',
                'middle_name',
                'phone',
                'email',
                'passport',
                'salary'
            ];
        WHEN 'veterinary_records' THEN
            v_fields := ARRAY[
                'diagnosis',
                'treatment'
            ];
        ELSE
            v_fields := ARRAY[]::TEXT[];
    END CASE;
    FOREACH v_field IN ARRAY v_fields
    LOOP
        IF p_data ? v_field
           AND p_data ->> v_field IS NOT NULL
        THEN
            p_data := jsonb_set(
                p_data,
                ARRAY[v_field],
                to_jsonb('***'::TEXT),
                FALSE
            );
        END IF;
    END LOOP;
    RETURN p_data;
END;
$$;


ALTER FUNCTION audit.mask_row_data(p_table_name text, p_data jsonb) OWNER TO postgres;

--
-- TOC entry 275 (class 1255 OID 33938)
-- Name: current_segment_id(); Type: FUNCTION; Schema: security; Owner: postgres
--

CREATE FUNCTION security.current_segment_id() RETURNS integer
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'security'
    AS $$
DECLARE
    v_segment_id INTEGER;
    v_role NAME;
BEGIN
    v_role := current_setting('role')::NAME;

    IF v_role = 'none' THEN
        v_role := session_user;
    END IF;

    SELECT sa.segment_id
    INTO v_segment_id
    FROM security.segment_access sa
    WHERE sa.login_role = v_role
      AND sa.segment_id::TEXT = current_setting('app.segment_id', TRUE)
      AND sa.actor_id::TEXT = current_setting('app.actor_id', TRUE);

    RETURN v_segment_id;
END;
$$;


ALTER FUNCTION security.current_segment_id() OWNER TO postgres;

--
-- TOC entry 284 (class 1255 OID 34047)
-- Name: guard_temp_delete(); Type: FUNCTION; Schema: security; Owner: zoo_jit_owner
--

CREATE FUNCTION security.guard_temp_delete() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'pg_temp'
    AS $$
DECLARE
    r NAME := COALESCE(
        NULLIF(current_setting('role'), 'none'),
        session_user
    )::NAME;

    e TEXT := current_setting(
        'app.temp_privilege_until', true
    );
BEGIN
    IF r = 'app_writer' THEN
        IF NOT EXISTS (
            SELECT 1
            FROM audit.temp_access_log l
            JOIN pg_stat_activity s
                ON s.pid = l.backend_pid
                AND s.backend_start = l.backend_start
            WHERE l.caller_role = r
              AND l.login_role = session_user
              AND l.backend_pid = pg_backend_pid()
              AND l.operation = 'delete_animal'
              AND l.expires_at > clock_timestamp()
              AND l.expires_at::TEXT = e
        )
        THEN
            RAISE EXCEPTION
            'Temporary privilege absent or expired'
            USING ERRCODE = '42501';
        END IF;
    END IF;
    IF TG_LEVEL = 'ROW' THEN
        RETURN OLD;
    END IF;
    RETURN NULL;
END;
$$;


ALTER FUNCTION security.guard_temp_delete() OWNER TO zoo_jit_owner;

--
-- TOC entry 280 (class 1255 OID 33937)
-- Name: set_session_ctx(integer, integer); Type: FUNCTION; Schema: security; Owner: postgres
--

CREATE FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'pg_catalog', 'security'
    AS $$
DECLARE
    v_role NAME;
BEGIN
    v_role := current_setting('role')::NAME;

    IF v_role = 'none' THEN
        v_role := session_user;
    END IF;

    IF NOT pg_has_role(session_user, v_role, 'MEMBER')
       AND v_role <> session_user THEN
        RAISE EXCEPTION 'Доступ запрещён: роль % недоступна пользователю %',
            v_role, session_user;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM security.segment_access
        WHERE login_role = v_role
          AND segment_id = p_segment_id
          AND actor_id = p_actor_id
    ) THEN
        RAISE EXCEPTION 'Доступ запрещён: роль % не имеет права на сегмент %',
            v_role, p_segment_id;
    END IF;

    PERFORM set_config('app.segment_id', p_segment_id::TEXT, TRUE);
    PERFORM set_config('app.actor_id', p_actor_id::TEXT, TRUE);
END;
$$;


ALTER FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 233 (class 1259 OID 33510)
-- Name: animals; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.animals (
    animal_id integer NOT NULL,
    name character varying(50) NOT NULL,
    species_id integer NOT NULL,
    enclosure_id integer,
    birth_date date,
    origin character varying(200),
    health_status character varying(30) DEFAULT 'healthy'::character varying,
    segment_id integer NOT NULL,
    CONSTRAINT animals_health_status_check CHECK (((health_status)::text = ANY ((ARRAY['healthy'::character varying, 'observation'::character varying, 'sick'::character varying, 'quarantine'::character varying, 'recovering'::character varying])::text[])))
);

ALTER TABLE ONLY app.animals FORCE ROW LEVEL SECURITY;


ALTER TABLE app.animals OWNER TO app_owner;

--
-- TOC entry 232 (class 1259 OID 33509)
-- Name: animals_animal_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.animals_animal_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.animals_animal_id_seq OWNER TO app_owner;

--
-- TOC entry 5374 (class 0 OID 0)
-- Dependencies: 232
-- Name: animals_animal_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.animals_animal_id_seq OWNED BY app.animals.animal_id;


--
-- TOC entry 241 (class 1259 OID 33584)
-- Name: diets; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.diets (
    diet_id integer NOT NULL,
    animal_id integer NOT NULL,
    product_id integer NOT NULL,
    quantity numeric(10,2) NOT NULL,
    frequency character varying(50) NOT NULL,
    segment_id integer NOT NULL,
    CONSTRAINT diets_quantity_check CHECK ((quantity > (0)::numeric))
);

ALTER TABLE ONLY app.diets FORCE ROW LEVEL SECURITY;


ALTER TABLE app.diets OWNER TO app_owner;

--
-- TOC entry 240 (class 1259 OID 33583)
-- Name: diets_diet_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.diets_diet_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.diets_diet_id_seq OWNER TO app_owner;

--
-- TOC entry 5377 (class 0 OID 0)
-- Dependencies: 240
-- Name: diets_diet_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.diets_diet_id_seq OWNED BY app.diets.diet_id;


--
-- TOC entry 235 (class 1259 OID 33532)
-- Name: employees; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.employees (
    employee_id integer NOT NULL,
    first_name character varying(50) NOT NULL,
    last_name character varying(50) NOT NULL,
    "position" character varying(100) NOT NULL,
    phone character varying(15),
    email character varying(100),
    passport character varying(20),
    salary numeric(12,2),
    hire_date date NOT NULL,
    middle_name character varying(50),
    segment_id integer NOT NULL,
    CONSTRAINT employees_salary_check CHECK ((salary >= (0)::numeric))
);

ALTER TABLE ONLY app.employees FORCE ROW LEVEL SECURITY;


ALTER TABLE app.employees OWNER TO app_owner;

--
-- TOC entry 234 (class 1259 OID 33531)
-- Name: employees_employee_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.employees_employee_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.employees_employee_id_seq OWNER TO app_owner;

--
-- TOC entry 5385 (class 0 OID 0)
-- Dependencies: 234
-- Name: employees_employee_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.employees_employee_id_seq OWNED BY app.employees.employee_id;


--
-- TOC entry 231 (class 1259 OID 33495)
-- Name: enclosures; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.enclosures (
    enclosure_id integer NOT NULL,
    name character varying(100) NOT NULL,
    type_id integer,
    area_sqm numeric(10,2),
    segment_id integer NOT NULL,
    CONSTRAINT enclosures_area_sqm_check CHECK ((area_sqm > (0)::numeric))
);

ALTER TABLE ONLY app.enclosures FORCE ROW LEVEL SECURITY;


ALTER TABLE app.enclosures OWNER TO app_owner;

--
-- TOC entry 230 (class 1259 OID 33494)
-- Name: enclosures_enclosure_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.enclosures_enclosure_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.enclosures_enclosure_id_seq OWNER TO app_owner;

--
-- TOC entry 5388 (class 0 OID 0)
-- Dependencies: 230
-- Name: enclosures_enclosure_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.enclosures_enclosure_id_seq OWNED BY app.enclosures.enclosure_id;


--
-- TOC entry 243 (class 1259 OID 33609)
-- Name: feeding_schedules; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.feeding_schedules (
    schedule_id integer NOT NULL,
    animal_id integer NOT NULL,
    employee_id integer,
    feeding_time time without time zone NOT NULL,
    notes character varying(255),
    segment_id integer NOT NULL
);

ALTER TABLE ONLY app.feeding_schedules FORCE ROW LEVEL SECURITY;


ALTER TABLE app.feeding_schedules OWNER TO app_owner;

--
-- TOC entry 242 (class 1259 OID 33608)
-- Name: feeding_schedules_schedule_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.feeding_schedules_schedule_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.feeding_schedules_schedule_id_seq OWNER TO app_owner;

--
-- TOC entry 5391 (class 0 OID 0)
-- Dependencies: 242
-- Name: feeding_schedules_schedule_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.feeding_schedules_schedule_id_seq OWNED BY app.feeding_schedules.schedule_id;


--
-- TOC entry 247 (class 1259 OID 33653)
-- Name: suppliers; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.suppliers (
    supplier_id integer NOT NULL,
    name character varying(150) NOT NULL,
    contact_person character varying(100),
    phone character varying(15),
    segment_id integer NOT NULL
);

ALTER TABLE ONLY app.suppliers FORCE ROW LEVEL SECURITY;


ALTER TABLE app.suppliers OWNER TO app_owner;

--
-- TOC entry 246 (class 1259 OID 33652)
-- Name: suppliers_supplier_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.suppliers_supplier_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.suppliers_supplier_id_seq OWNER TO app_owner;

--
-- TOC entry 5394 (class 0 OID 0)
-- Dependencies: 246
-- Name: suppliers_supplier_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.suppliers_supplier_id_seq OWNED BY app.suppliers.supplier_id;


--
-- TOC entry 239 (class 1259 OID 33565)
-- Name: tickets; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.tickets (
    ticket_id integer NOT NULL,
    visitor_id integer NOT NULL,
    visit_date date NOT NULL,
    price numeric(10,2) NOT NULL,
    ticket_type character varying(30) DEFAULT 'standard'::character varying,
    segment_id integer NOT NULL,
    CONSTRAINT chk_ticket_price CHECK (((((ticket_type)::text = 'child'::text) AND (price <= (500)::numeric)) OR (((ticket_type)::text = 'standard'::text) AND (price >= (1)::numeric)) OR (((ticket_type)::text = 'vip'::text) AND (price >= (1000)::numeric)) OR ((ticket_type)::text = 'group'::text))),
    CONSTRAINT tickets_ticket_type_check CHECK (((ticket_type)::text = ANY ((ARRAY['standard'::character varying, 'child'::character varying, 'vip'::character varying, 'group'::character varying])::text[])))
);

ALTER TABLE ONLY app.tickets FORCE ROW LEVEL SECURITY;


ALTER TABLE app.tickets OWNER TO app_owner;

--
-- TOC entry 238 (class 1259 OID 33564)
-- Name: tickets_ticket_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.tickets_ticket_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.tickets_ticket_id_seq OWNER TO app_owner;

--
-- TOC entry 5402 (class 0 OID 0)
-- Dependencies: 238
-- Name: tickets_ticket_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.tickets_ticket_id_seq OWNED BY app.tickets.ticket_id;


--
-- TOC entry 257 (class 1259 OID 33979)
-- Name: v_animals_report; Type: VIEW; Schema: app; Owner: postgres
--

CREATE VIEW app.v_animals_report WITH (security_barrier='true', security_invoker='true') AS
 SELECT segment_id,
    count(*) AS animal_count
   FROM app.animals
  GROUP BY segment_id;


ALTER VIEW app.v_animals_report OWNER TO postgres;

--
-- TOC entry 256 (class 1259 OID 33975)
-- Name: v_animals_work; Type: VIEW; Schema: app; Owner: postgres
--

CREATE VIEW app.v_animals_work WITH (security_invoker='true') AS
 SELECT animal_id,
    name,
    species_id,
    enclosure_id,
    birth_date,
    segment_id
   FROM app.animals
  WHERE ((segment_id = 1) AND (enclosure_id IS NOT NULL))
  WITH CASCADED CHECK OPTION;


ALTER VIEW app.v_animals_work OWNER TO postgres;

--
-- TOC entry 245 (class 1259 OID 33631)
-- Name: veterinary_records; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.veterinary_records (
    record_id integer NOT NULL,
    animal_id integer NOT NULL,
    vet_id integer,
    visit_date date NOT NULL,
    diagnosis character varying(255),
    treatment character varying(255),
    segment_id integer NOT NULL
);

ALTER TABLE ONLY app.veterinary_records FORCE ROW LEVEL SECURITY;


ALTER TABLE app.veterinary_records OWNER TO app_owner;

--
-- TOC entry 244 (class 1259 OID 33630)
-- Name: veterinary_records_record_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.veterinary_records_record_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.veterinary_records_record_id_seq OWNER TO app_owner;

--
-- TOC entry 5407 (class 0 OID 0)
-- Dependencies: 244
-- Name: veterinary_records_record_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.veterinary_records_record_id_seq OWNED BY app.veterinary_records.record_id;


--
-- TOC entry 237 (class 1259 OID 33551)
-- Name: visitors; Type: TABLE; Schema: app; Owner: app_owner
--

CREATE TABLE app.visitors (
    visitor_id integer NOT NULL,
    first_name character varying(50) NOT NULL,
    last_name character varying(50) NOT NULL,
    phone character varying(15),
    email character varying(100),
    segment_id integer NOT NULL
);

ALTER TABLE ONLY app.visitors FORCE ROW LEVEL SECURITY;


ALTER TABLE app.visitors OWNER TO app_owner;

--
-- TOC entry 236 (class 1259 OID 33550)
-- Name: visitors_visitor_id_seq; Type: SEQUENCE; Schema: app; Owner: app_owner
--

CREATE SEQUENCE app.visitors_visitor_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE app.visitors_visitor_id_seq OWNER TO app_owner;

--
-- TOC entry 5411 (class 0 OID 0)
-- Dependencies: 236
-- Name: visitors_visitor_id_seq; Type: SEQUENCE OWNED BY; Schema: app; Owner: app_owner
--

ALTER SEQUENCE app.visitors_visitor_id_seq OWNED BY app.visitors.visitor_id;


--
-- TOC entry 253 (class 1259 OID 33798)
-- Name: function_calls; Type: TABLE; Schema: audit; Owner: app_owner
--

CREATE TABLE audit.function_calls (
    call_id integer NOT NULL,
    call_time timestamp with time zone DEFAULT now(),
    function_name text NOT NULL,
    caller_role text NOT NULL,
    input_params jsonb,
    success boolean NOT NULL
);


ALTER TABLE audit.function_calls OWNER TO app_owner;

--
-- TOC entry 252 (class 1259 OID 33797)
-- Name: function_calls_call_id_seq; Type: SEQUENCE; Schema: audit; Owner: app_owner
--

CREATE SEQUENCE audit.function_calls_call_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE audit.function_calls_call_id_seq OWNER TO app_owner;

--
-- TOC entry 5414 (class 0 OID 0)
-- Dependencies: 252
-- Name: function_calls_call_id_seq; Type: SEQUENCE OWNED BY; Schema: audit; Owner: app_owner
--

ALTER SEQUENCE audit.function_calls_call_id_seq OWNED BY audit.function_calls.call_id;


--
-- TOC entry 249 (class 1259 OID 33701)
-- Name: login_log; Type: TABLE; Schema: audit; Owner: postgres
--

CREATE TABLE audit.login_log (
    log_id integer NOT NULL,
    login_time timestamp with time zone DEFAULT now(),
    username character varying(63) NOT NULL,
    client_ip inet
);


ALTER TABLE audit.login_log OWNER TO postgres;

--
-- TOC entry 248 (class 1259 OID 33700)
-- Name: login_log_log_id_seq; Type: SEQUENCE; Schema: audit; Owner: postgres
--

CREATE SEQUENCE audit.login_log_log_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE audit.login_log_log_id_seq OWNER TO postgres;

--
-- TOC entry 5417 (class 0 OID 0)
-- Dependencies: 248
-- Name: login_log_log_id_seq; Type: SEQUENCE OWNED BY; Schema: audit; Owner: postgres
--

ALTER SEQUENCE audit.login_log_log_id_seq OWNED BY audit.login_log.log_id;


--
-- TOC entry 259 (class 1259 OID 33984)
-- Name: row_change_log; Type: TABLE; Schema: audit; Owner: postgres
--

CREATE TABLE audit.row_change_log (
    log_id bigint NOT NULL,
    change_time timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    login_role text NOT NULL,
    actor_role text NOT NULL,
    table_schema text NOT NULL,
    table_name text NOT NULL,
    operation text NOT NULL,
    row_id integer NOT NULL,
    segment_id integer NOT NULL,
    old_data jsonb,
    new_data jsonb,
    CONSTRAINT row_change_log_operation_check CHECK ((operation = ANY (ARRAY['UPDATE'::text, 'DELETE'::text])))
);


ALTER TABLE audit.row_change_log OWNER TO postgres;

--
-- TOC entry 260 (class 1259 OID 34008)
-- Name: row_change_log_archive; Type: TABLE; Schema: audit; Owner: postgres
--

CREATE TABLE audit.row_change_log_archive (
    log_id bigint CONSTRAINT row_change_log_log_id_not_null NOT NULL,
    change_time timestamp with time zone DEFAULT clock_timestamp() CONSTRAINT row_change_log_change_time_not_null NOT NULL,
    login_role text CONSTRAINT row_change_log_login_role_not_null NOT NULL,
    actor_role text CONSTRAINT row_change_log_actor_role_not_null NOT NULL,
    table_schema text CONSTRAINT row_change_log_table_schema_not_null NOT NULL,
    table_name text CONSTRAINT row_change_log_table_name_not_null NOT NULL,
    operation text CONSTRAINT row_change_log_operation_not_null NOT NULL,
    row_id integer CONSTRAINT row_change_log_row_id_not_null NOT NULL,
    segment_id integer CONSTRAINT row_change_log_segment_id_not_null NOT NULL,
    old_data jsonb,
    new_data jsonb,
    CONSTRAINT row_change_log_operation_check CHECK ((operation = ANY (ARRAY['UPDATE'::text, 'DELETE'::text])))
);


ALTER TABLE audit.row_change_log_archive OWNER TO postgres;

--
-- TOC entry 258 (class 1259 OID 33983)
-- Name: row_change_log_log_id_seq; Type: SEQUENCE; Schema: audit; Owner: postgres
--

ALTER TABLE audit.row_change_log ALTER COLUMN log_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.row_change_log_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 262 (class 1259 OID 34028)
-- Name: temp_access_log; Type: TABLE; Schema: audit; Owner: postgres
--

CREATE TABLE audit.temp_access_log (
    request_id bigint NOT NULL,
    request_time timestamp with time zone NOT NULL,
    caller_role name NOT NULL,
    login_role name NOT NULL,
    operation text NOT NULL,
    expires_at timestamp with time zone NOT NULL,
    backend_pid integer NOT NULL,
    backend_start timestamp with time zone NOT NULL,
    CONSTRAINT temp_access_log_check CHECK ((expires_at > request_time)),
    CONSTRAINT temp_access_log_operation_check CHECK ((operation = 'delete_animal'::text))
);


ALTER TABLE audit.temp_access_log OWNER TO postgres;

--
-- TOC entry 261 (class 1259 OID 34027)
-- Name: temp_access_log_request_id_seq; Type: SEQUENCE; Schema: audit; Owner: postgres
--

ALTER TABLE audit.temp_access_log ALTER COLUMN request_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME audit.temp_access_log_request_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- TOC entry 229 (class 1259 OID 33484)
-- Name: enclosure_types; Type: TABLE; Schema: ref; Owner: app_owner
--

CREATE TABLE ref.enclosure_types (
    type_id integer NOT NULL,
    type_name character varying(50) NOT NULL
);


ALTER TABLE ref.enclosure_types OWNER TO app_owner;

--
-- TOC entry 228 (class 1259 OID 33483)
-- Name: enclosure_types_type_id_seq; Type: SEQUENCE; Schema: ref; Owner: app_owner
--

CREATE SEQUENCE ref.enclosure_types_type_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE ref.enclosure_types_type_id_seq OWNER TO app_owner;

--
-- TOC entry 5424 (class 0 OID 0)
-- Dependencies: 228
-- Name: enclosure_types_type_id_seq; Type: SEQUENCE OWNED BY; Schema: ref; Owner: app_owner
--

ALTER SEQUENCE ref.enclosure_types_type_id_seq OWNED BY ref.enclosure_types.type_id;


--
-- TOC entry 227 (class 1259 OID 33471)
-- Name: products; Type: TABLE; Schema: ref; Owner: app_owner
--

CREATE TABLE ref.products (
    product_id integer NOT NULL,
    name character varying(100) NOT NULL,
    unit character varying(20) NOT NULL,
    calories_per_100g integer,
    CONSTRAINT products_calories_per_100g_check CHECK ((calories_per_100g >= 0))
);


ALTER TABLE ref.products OWNER TO app_owner;

--
-- TOC entry 226 (class 1259 OID 33470)
-- Name: products_product_id_seq; Type: SEQUENCE; Schema: ref; Owner: app_owner
--

CREATE SEQUENCE ref.products_product_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE ref.products_product_id_seq OWNER TO app_owner;

--
-- TOC entry 5427 (class 0 OID 0)
-- Dependencies: 226
-- Name: products_product_id_seq; Type: SEQUENCE OWNED BY; Schema: ref; Owner: app_owner
--

ALTER SEQUENCE ref.products_product_id_seq OWNED BY ref.products.product_id;


--
-- TOC entry 254 (class 1259 OID 33847)
-- Name: segment; Type: TABLE; Schema: ref; Owner: postgres
--

CREATE TABLE ref.segment (
    segment_id integer NOT NULL,
    segment_name character varying(100) NOT NULL,
    description text
);


ALTER TABLE ref.segment OWNER TO postgres;

--
-- TOC entry 225 (class 1259 OID 33457)
-- Name: species; Type: TABLE; Schema: ref; Owner: app_owner
--

CREATE TABLE ref.species (
    species_id integer NOT NULL,
    name character varying(100) NOT NULL,
    class character varying(50) NOT NULL,
    habitat character varying(255)
);


ALTER TABLE ref.species OWNER TO app_owner;

--
-- TOC entry 224 (class 1259 OID 33456)
-- Name: species_species_id_seq; Type: SEQUENCE; Schema: ref; Owner: app_owner
--

CREATE SEQUENCE ref.species_species_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE ref.species_species_id_seq OWNER TO app_owner;

--
-- TOC entry 5430 (class 0 OID 0)
-- Dependencies: 224
-- Name: species_species_id_seq; Type: SEQUENCE OWNED BY; Schema: ref; Owner: app_owner
--

ALTER SEQUENCE ref.species_species_id_seq OWNED BY ref.species.species_id;


--
-- TOC entry 255 (class 1259 OID 33922)
-- Name: segment_access; Type: TABLE; Schema: security; Owner: postgres
--

CREATE TABLE security.segment_access (
    login_role name NOT NULL,
    segment_id integer NOT NULL,
    actor_id integer NOT NULL
);


ALTER TABLE security.segment_access OWNER TO postgres;

--
-- TOC entry 251 (class 1259 OID 33714)
-- Name: ticket_webhooks; Type: TABLE; Schema: stg; Owner: app_owner
--

CREATE TABLE stg.ticket_webhooks (
    webhook_id integer NOT NULL,
    provider_name character varying(50) NOT NULL,
    payload character varying(1000) NOT NULL,
    signature character varying(255) NOT NULL,
    received_at timestamp without time zone DEFAULT now() NOT NULL,
    is_verified boolean DEFAULT false NOT NULL
);


ALTER TABLE stg.ticket_webhooks OWNER TO app_owner;

--
-- TOC entry 250 (class 1259 OID 33713)
-- Name: ticket_webhooks_webhook_id_seq; Type: SEQUENCE; Schema: stg; Owner: app_owner
--

CREATE SEQUENCE stg.ticket_webhooks_webhook_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE stg.ticket_webhooks_webhook_id_seq OWNER TO app_owner;

--
-- TOC entry 5433 (class 0 OID 0)
-- Dependencies: 250
-- Name: ticket_webhooks_webhook_id_seq; Type: SEQUENCE OWNED BY; Schema: stg; Owner: app_owner
--

ALTER SEQUENCE stg.ticket_webhooks_webhook_id_seq OWNED BY stg.ticket_webhooks.webhook_id;


--
-- TOC entry 4984 (class 2604 OID 33513)
-- Name: animals animal_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.animals ALTER COLUMN animal_id SET DEFAULT nextval('app.animals_animal_id_seq'::regclass);


--
-- TOC entry 4990 (class 2604 OID 33587)
-- Name: diets diet_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets ALTER COLUMN diet_id SET DEFAULT nextval('app.diets_diet_id_seq'::regclass);


--
-- TOC entry 4986 (class 2604 OID 33535)
-- Name: employees employee_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees ALTER COLUMN employee_id SET DEFAULT nextval('app.employees_employee_id_seq'::regclass);


--
-- TOC entry 4983 (class 2604 OID 33498)
-- Name: enclosures enclosure_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.enclosures ALTER COLUMN enclosure_id SET DEFAULT nextval('app.enclosures_enclosure_id_seq'::regclass);


--
-- TOC entry 4991 (class 2604 OID 33612)
-- Name: feeding_schedules schedule_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.feeding_schedules ALTER COLUMN schedule_id SET DEFAULT nextval('app.feeding_schedules_schedule_id_seq'::regclass);


--
-- TOC entry 4993 (class 2604 OID 33656)
-- Name: suppliers supplier_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.suppliers ALTER COLUMN supplier_id SET DEFAULT nextval('app.suppliers_supplier_id_seq'::regclass);


--
-- TOC entry 4988 (class 2604 OID 33568)
-- Name: tickets ticket_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.tickets ALTER COLUMN ticket_id SET DEFAULT nextval('app.tickets_ticket_id_seq'::regclass);


--
-- TOC entry 4992 (class 2604 OID 33634)
-- Name: veterinary_records record_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.veterinary_records ALTER COLUMN record_id SET DEFAULT nextval('app.veterinary_records_record_id_seq'::regclass);


--
-- TOC entry 4987 (class 2604 OID 33554)
-- Name: visitors visitor_id; Type: DEFAULT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.visitors ALTER COLUMN visitor_id SET DEFAULT nextval('app.visitors_visitor_id_seq'::regclass);


--
-- TOC entry 4999 (class 2604 OID 33801)
-- Name: function_calls call_id; Type: DEFAULT; Schema: audit; Owner: app_owner
--

ALTER TABLE ONLY audit.function_calls ALTER COLUMN call_id SET DEFAULT nextval('audit.function_calls_call_id_seq'::regclass);


--
-- TOC entry 4994 (class 2604 OID 33704)
-- Name: login_log log_id; Type: DEFAULT; Schema: audit; Owner: postgres
--

ALTER TABLE ONLY audit.login_log ALTER COLUMN log_id SET DEFAULT nextval('audit.login_log_log_id_seq'::regclass);


--
-- TOC entry 4982 (class 2604 OID 33487)
-- Name: enclosure_types type_id; Type: DEFAULT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.enclosure_types ALTER COLUMN type_id SET DEFAULT nextval('ref.enclosure_types_type_id_seq'::regclass);


--
-- TOC entry 4981 (class 2604 OID 33474)
-- Name: products product_id; Type: DEFAULT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.products ALTER COLUMN product_id SET DEFAULT nextval('ref.products_product_id_seq'::regclass);


--
-- TOC entry 4980 (class 2604 OID 33460)
-- Name: species species_id; Type: DEFAULT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.species ALTER COLUMN species_id SET DEFAULT nextval('ref.species_species_id_seq'::regclass);


--
-- TOC entry 4996 (class 2604 OID 33717)
-- Name: ticket_webhooks webhook_id; Type: DEFAULT; Schema: stg; Owner: app_owner
--

ALTER TABLE ONLY stg.ticket_webhooks ALTER COLUMN webhook_id SET DEFAULT nextval('stg.ticket_webhooks_webhook_id_seq'::regclass);


--
-- TOC entry 5323 (class 0 OID 33510)
-- Dependencies: 233
-- Data for Name: animals; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.animals (animal_id, name, species_id, enclosure_id, birth_date, origin, health_status, segment_id) FROM stdin;
5	Умка	5	5	2014-12-01	Природа, Арктика	recovering	1
6	Розали	6	6	2019-04-11	Питомник Чили	healthy	1
7	Конг	7	7	2012-09-30	Природа, Конго	healthy	1
8	Крок	8	8	2017-06-22	Питомник Египта	sick	1
9	Скиппи	9	9	2021-02-14	Природа, Австралия	healthy	1
10	Амур	10	10	2013-08-08	Природа, Приморье	quarantine	1
12	Тест-writer	1	1	2024-01-01	Питомник	observation	1
2	Шерхан	2	2	2018-03-15	Природа, Индия	observation	1
4	Пингвинчик	4	4	2020-01-05	Природа, Антарктида	quarantine	1
3	Длинношеий	3	3	2016-07-20	Питомник Танзании	recovering	1
1	Джамбо	1	1	2015-05-10	Питомник Кении	healthy	1
11	Тест-аудит	1	1	2024-01-01	Питомник	observation	1
16	Тест-JIT-2	1	1	2024-01-01	Питомник	healthy	1
\.


--
-- TOC entry 5331 (class 0 OID 33584)
-- Dependencies: 241
-- Data for Name: diets; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.diets (diet_id, animal_id, product_id, quantity, frequency, segment_id) FROM stdin;
1	1	1	50.00	2 раза в день	1
2	1	5	20.00	1 раз в день	1
3	2	1	15.00	1 раз в день	1
4	2	3	5.00	2 раза в день	1
5	3	10	30.00	3 раза в день	1
6	4	2	5.00	2 раза в день	1
7	5	2	20.00	1 раз в день	1
8	6	2	3.00	2 раза в день	1
9	7	3	10.00	2 раза в день	1
10	8	1	10.00	1 раз в 2 дня	1
11	9	4	5.00	2 раза в день	1
12	10	1	12.00	1 раз в день	1
14	9	5	10.00	1 раз в день	1
15	9	6	5.00	1 раз в день	1
22	5	6	10.00	1 раз в день	1
26	1	2	7.00	1 раз в день	1
\.


--
-- TOC entry 5325 (class 0 OID 33532)
-- Dependencies: 235
-- Data for Name: employees; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.employees (employee_id, first_name, last_name, "position", phone, email, passport, salary, hire_date, middle_name, segment_id) FROM stdin;
2	Игорь	Петров	Ветеринар	89130000002	igor@zoo.ru	5002 234567	95000.00	2012-03-20	Иванович	2
3	Анна	Иванова	Смотритель	89130000003	anna@zoo.ru	5003 345678	65000.00	2015-06-10	Сергеевна	1
4	Сергей	Кузнецов	Смотритель	89130000004	sergey@zoo.ru	5004 456789	65000.00	2016-09-05	Сергеевич	1
5	Мария	Волкова	Ветеринар	89130000005	maria@zoo.ru	5005 567890	95000.00	2018-02-28	Владимировна	2
6	Дмитрий	Соколов	Кипер	89130000006	dmitry@zoo.ru	5006 678901	55000.00	2017-11-12	Алексеевич	1
7	Елена	Морозова	Кипер	89130000007	elena@zoo.ru	5007 789012	55000.00	2019-04-03	Петровна	1
8	Николай	Лебедев	Охранник	89130000008	nikolay@zoo.ru	5008 890123	45000.00	2020-07-19	Игоревич	4
9	Татьяна	Новикова	Кассир	89130000009	tatiana@zoo.ru	5009 901234	48000.00	2021-05-01	Александровна	3
10	Андрей	Егоров	Смотритель	89130000010	andrey@zoo.ru	5010 012345	65000.00	2022-08-15	Васильевич	1
1	Ольга	Смирнова	Директор	89130000001	olga@zoo.ru	5001 123456	150000.00	2010-01-15	Михайловна	4
\.


--
-- TOC entry 5321 (class 0 OID 33495)
-- Dependencies: 231
-- Data for Name: enclosures; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.enclosures (enclosure_id, name, type_id, area_sqm, segment_id) FROM stdin;
1	Саванна	5	5000.00	1
2	Тигриный вольер	1	800.00	1
3	Жираф-парк	5	3000.00	1
4	Пингвинарий	2	500.00	1
5	Арктика	5	2000.00	1
6	Фламинго-пруд	4	400.00	1
7	Лес горилл	1	1500.00	1
8	Крокодилий пруд	2	600.00	1
9	Кенгуру-загон	5	1200.00	1
10	Амурский лес	1	900.00	1
\.


--
-- TOC entry 5333 (class 0 OID 33609)
-- Dependencies: 243
-- Data for Name: feeding_schedules; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.feeding_schedules (schedule_id, animal_id, employee_id, feeding_time, notes, segment_id) FROM stdin;
1	1	3	08:00:00	Утреннее кормление	1
2	2	4	09:00:00	Мясо	1
3	3	6	10:00:00	Сено и овощи	1
4	4	7	11:00:00	Рыба	1
5	5	3	12:00:00	Рыба и мясо	1
6	6	4	13:00:00	Комбикорм	1
7	7	6	14:00:00	Фрукты	1
8	8	7	15:00:00	Мясо	1
9	9	3	16:00:00	Овощи	1
10	10	4	17:00:00	Мясо	1
\.


--
-- TOC entry 5337 (class 0 OID 33653)
-- Dependencies: 247
-- Data for Name: suppliers; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.suppliers (supplier_id, name, contact_person, phone, segment_id) FROM stdin;
1	Мясокомбинат №1	Иванов И.И.	84951112233	4
2	Рыбхоз "Волга"	Петров П.П.	84952223344	4
3	Фрукт-Опт	Сидоров С.С.	84953334455	4
4	Овощебаза	Кузнецова А.А.	84954445566	4
5	Сено-Трейд	Морозов М.М.	84955556677	4
6	Комбикорм-Юг	Волков В.В.	84956667788	4
7	Молочный двор	Зайцева З.З.	84957778899	4
8	Птицефабрика	Белов Б.Б.	84958889900	4
9	Орех-Экспорт	Орлов О.О.	84959990011	4
10	Зелёный мир	Фёдорова Ф.Ф.	84951001122	4
\.


--
-- TOC entry 5329 (class 0 OID 33565)
-- Dependencies: 239
-- Data for Name: tickets; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.tickets (ticket_id, visitor_id, visit_date, price, ticket_type, segment_id) FROM stdin;
1	1	2025-06-01	500.00	standard	3
2	2	2025-06-01	250.00	child	3
3	3	2025-06-02	1000.00	vip	3
4	4	2025-06-02	500.00	standard	3
5	5	2025-06-03	500.00	standard	3
6	6	2025-06-03	250.00	child	3
7	7	2025-06-04	500.00	standard	3
8	8	2025-06-04	1000.00	vip	3
9	9	2025-06-05	500.00	standard	3
10	10	2025-06-05	250.00	child	3
11	1	2026-11-13	500.00	standard	3
12	1	2026-11-13	500.00	standard	3
20017	2	2026-11-13	500.00	standard	3
20018	3	2026-11-13	1500.00	vip	3
20019	4	2026-11-13	250.00	child	3
20020	1	2026-11-27	500.00	standard	3
20030	3	2026-11-27	500.00	standard	3
\.


--
-- TOC entry 5335 (class 0 OID 33631)
-- Dependencies: 245
-- Data for Name: veterinary_records; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.veterinary_records (record_id, animal_id, vet_id, visit_date, diagnosis, treatment, segment_id) FROM stdin;
1	1	2	2025-06-01	Профилактический осмотр	Здоров	2
2	2	5	2025-06-02	Вакцинация	Прививка от бешенства	2
3	3	2	2025-06-03	Проблемы с пищеварением	Диета	2
4	4	5	2025-06-04	Профилактический осмотр	Здоров	2
5	5	2	2025-06-05	Восстановление после травмы	Физиотерапия	2
6	6	5	2025-06-06	Профилактический осмотр	Здоров	2
7	7	2	2025-06-07	Плановый осмотр	Здоров	2
8	8	5	2025-06-08	Инфекция	Антибиотики	2
9	9	2	2025-06-09	Профилактический осмотр	Здоров	2
10	10	5	2025-06-10	Карантин	Изоляция	2
\.


--
-- TOC entry 5327 (class 0 OID 33551)
-- Dependencies: 237
-- Data for Name: visitors; Type: TABLE DATA; Schema: app; Owner: app_owner
--

COPY app.visitors (visitor_id, first_name, last_name, phone, email, segment_id) FROM stdin;
1	Иван	Сидоров	89001112233	ivan@mail.ru	3
2	Пётр	Смирнов	89002223344	petr@mail.ru	3
3	Анна	Ковалёва	89003334455	anna.k@mail.ru	3
4	Мария	Попова	89004445566	maria.p@mail.ru	3
5	Дмитрий	Волков	89005556677	dmitry.v@mail.ru	3
6	Екатерина	Зайцева	89006667788	ekaterina@mail.ru	3
7	Алексей	Морозов	89007778899	alexey@mail.ru	3
8	Ольга	Белова	89008889900	olga.b@mail.ru	3
9	Сергей	Орлов	89009990011	sergey.o@mail.ru	3
10	Наталья	Фёдорова	89001001122	natalia@mail.ru	3
\.


--
-- TOC entry 5343 (class 0 OID 33798)
-- Dependencies: 253
-- Data for Name: function_calls; Type: TABLE DATA; Schema: audit; Owner: app_owner
--

COPY audit.function_calls (call_id, call_time, function_name, caller_role, input_params, success) FROM stdin;
1	2026-11-13 04:41:33.498987+07	safe_sell_ticket	postgres	{"type": "standard", "price": 500, "visitor_id": 1}	t
4	2026-11-13 04:43:11.781904+07	safe_update_animal_health	postgres	{"animal_id": 1, "new_status": "sick"}	t
5	2026-11-13 04:44:59.470289+07	safe_update_animal_health	postgres	{"animal_id": 2, "new_status": "observation"}	t
11	2026-11-13 04:54:49.638654+07	safe_sell_ticket	postgres	{"type": "standard", "price": 500, "visitor_id": 2}	t
12	2026-11-13 04:54:49.638654+07	safe_sell_ticket	postgres	{"type": "vip", "price": 1500, "visitor_id": 3}	t
13	2026-11-13 04:54:49.638654+07	safe_sell_ticket	postgres	{"type": "child", "price": 250, "visitor_id": 4}	t
14	2026-11-13 04:54:49.638654+07	safe_update_animal_health	postgres	{"animal_id": 3, "new_status": "recovering"}	t
15	2026-11-13 04:54:49.638654+07	safe_update_animal_health	postgres	{"animal_id": 4, "new_status": "quarantine"}	t
16	2026-11-13 04:54:49.638654+07	safe_add_diet	postgres	{"quantity": 10, "animal_id": 9, "product_id": 5}	t
17	2026-11-13 04:54:49.638654+07	safe_add_diet	postgres	{"quantity": 5, "animal_id": 9, "product_id": 6}	t
24	2026-11-27 00:11:47.963131+07	safe_sell_ticket	postgres	{"type": "standard", "price": 500, "visitor_id": 1}	t
27	2026-11-27 00:20:18.30462+07	safe_update_animal_health	postgres	{"animal_id": 3, "new_status": "recovering"}	t
38	2026-11-27 00:53:42.952365+07	safe_add_diet	postgres	{"quantity": 10, "animal_id": 5, "product_id": 6}	t
48	2026-11-27 02:11:46.355417+07	safe_add_diet	postgres	{"quantity": 7, "animal_id": 1, "product_id": 2}	t
49	2026-11-27 02:11:57.377048+07	safe_add_diet	postgres	{"quantity": 0, "animal_id": 1, "product_id": 2}	f
50	2026-11-27 02:17:23.476053+07	safe_update_animal_health	postgres	{"animal_id": 1, "new_status": "healthy"}	t
51	2026-11-27 02:17:33.729954+07	safe_update_animal_health	postgres	{"animal_id": 1, "new_status": "unknown"}	f
52	2026-11-27 02:18:33.644484+07	safe_sell_ticket	postgres	{"type": "standard", "price": 500, "visitor_id": 3}	t
53	2026-11-27 02:18:43.801293+07	safe_sell_ticket	postgres	{"type": "vip", "price": 500, "visitor_id": 3}	f
\.


--
-- TOC entry 5339 (class 0 OID 33701)
-- Dependencies: 249
-- Data for Name: login_log; Type: TABLE DATA; Schema: audit; Owner: postgres
--

COPY audit.login_log (log_id, login_time, username, client_ip) FROM stdin;
1	2026-10-16 16:40:08.743106+07	postgres	127.0.0.1
2	2026-10-16 16:40:21.160044+07	postgres	127.0.0.1
3	2026-10-16 16:40:21.171486+07	postgres	127.0.0.1
4	2026-10-16 16:40:41.412785+07	postgres	127.0.0.1
5	2026-10-30 13:36:54.099965+07	postgres	::1
6	2026-10-30 13:36:57.73376+07	postgres	::1
7	2026-10-30 13:37:22.928819+07	postgres	::1
8	2026-10-30 13:37:32.467553+07	postgres	::1
9	2026-10-30 13:39:41.151587+07	postgres	::1
10	2026-10-30 13:39:45.342247+07	postgres	::1
11	2026-10-30 13:40:00.882945+07	postgres	::1
12	2026-10-30 13:40:00.985222+07	postgres	::1
13	2026-10-30 13:40:07.105471+07	postgres	::1
14	2026-10-30 15:45:52.144819+07	postgres	::1
15	2026-10-30 15:50:29.134627+07	postgres	::1
16	2026-10-30 15:50:29.138568+07	postgres	::1
17	2026-10-30 15:54:11.151706+07	postgres	::1
18	2026-10-30 15:59:53.246474+07	postgres	::1
19	2026-11-11 23:06:41.441757+07	postgres	::1
20	2026-11-11 23:06:41.712272+07	postgres	::1
21	2026-11-11 23:11:18.662938+07	postgres	::1
22	2026-11-11 23:11:27.964028+07	postgres	::1
23	2026-11-11 23:11:27.985974+07	postgres	::1
24	2026-11-11 23:11:35.162042+07	postgres	::1
25	2026-11-11 23:35:48.100412+07	postgres	::1
26	2026-11-11 23:35:53.448296+07	postgres	::1
27	2026-11-12 12:22:15.669781+07	postgres	::1
29	2026-11-13 00:59:46.094344+07	postgres	::1
28	2026-11-13 00:59:46.094347+07	postgres	::1
30	2026-11-13 00:59:57.470812+07	postgres	::1
31	2026-11-13 00:59:57.470677+07	postgres	::1
32	2026-11-13 01:00:07.229061+07	postgres	::1
33	2026-11-13 12:10:28.701101+07	postgres	::1
34	2026-11-13 12:10:29.371621+07	postgres	::1
35	2026-11-13 12:14:29.961969+07	postgres	::1
36	2026-11-13 12:14:32.678335+07	postgres	::1
37	2026-11-13 12:44:13.310023+07	postgres	::1
38	2026-11-13 12:44:18.030601+07	postgres	::1
39	2026-11-13 12:44:34.703605+07	postgres	::1
40	2026-11-13 14:14:48.813729+07	postgres	::1
41	2026-11-13 14:14:48.868803+07	postgres	::1
42	2026-11-13 14:14:52.229207+07	postgres	::1
43	2026-11-13 14:14:52.407919+07	postgres	::1
44	2026-11-13 14:16:09.750474+07	postgres	::1
45	2026-11-13 14:16:09.81306+07	postgres	::1
46	2026-11-13 14:16:11.621918+07	postgres	::1
47	2026-11-13 14:16:11.683927+07	postgres	::1
48	2026-11-13 14:16:39.944432+07	postgres	::1
49	2026-11-13 14:16:40.021264+07	postgres	::1
50	2026-11-13 14:16:53.878524+07	postgres	::1
51	2026-11-13 14:16:55.14429+07	postgres	::1
52	2026-11-13 14:16:55.767084+07	postgres	::1
53	2026-11-13 14:17:29.739994+07	postgres	::1
54	2026-11-13 14:17:29.767388+07	postgres	::1
55	2026-11-13 14:17:31.424018+07	postgres	::1
56	2026-11-13 14:17:31.759292+07	postgres	::1
57	2026-11-13 14:18:41.506612+07	postgres	::1
58	2026-11-13 15:35:23.762646+07	postgres	::1
59	2026-11-13 15:35:27.377608+07	postgres	::1
60	2026-11-13 15:35:47.675798+07	postgres	::1
61	2026-11-26 14:09:34.481621+07	postgres	::1
62	2026-11-26 14:09:35.663312+07	postgres	::1
63	2026-11-26 14:14:16.195282+07	postgres	::1
64	2026-11-26 14:14:16.202965+07	postgres	::1
65	2026-11-26 14:19:18.364679+07	postgres	::1
66	2026-11-26 14:19:26.481279+07	postgres	::1
67	2026-11-26 14:19:49.049915+07	postgres	::1
68	2026-11-26 23:54:36.271659+07	postgres	::1
69	2026-11-26 23:54:36.962495+07	postgres	::1
70	2026-11-26 23:54:37.128237+07	postgres	::1
71	2026-11-26 23:57:33.956026+07	postgres	::1
72	2026-11-26 23:57:41.71891+07	postgres	::1
73	2026-11-27 12:02:08.859202+07	postgres	::1
74	2026-11-27 13:12:08.347176+07	postgres	::1
75	2026-12-09 22:41:10.89283+07	postgres	::1
76	2026-12-09 22:41:11.563765+07	postgres	::1
77	2026-12-09 22:41:11.632702+07	postgres	::1
78	2026-12-09 22:41:11.723162+07	postgres	::1
79	2026-12-09 22:45:05.783307+07	postgres	::1
80	2026-12-09 22:45:05.783832+07	postgres	::1
81	2026-12-10 00:02:43.189371+07	postgres	::1
82	2026-12-10 00:02:59.511971+07	postgres	::1
83	2026-12-10 16:27:36.559887+07	postgres	::1
84	2026-12-10 16:46:15.4539+07	postgres	::1
85	2026-12-11 14:01:03.041965+07	postgres	::1
\.


--
-- TOC entry 5347 (class 0 OID 33984)
-- Dependencies: 259
-- Data for Name: row_change_log; Type: TABLE DATA; Schema: audit; Owner: postgres
--

COPY audit.row_change_log (log_id, change_time, login_role, actor_role, table_schema, table_name, operation, row_id, segment_id, old_data, new_data) FROM stdin;
1	2026-12-10 22:57:43.720944+07	postgres	app_writer	app	animals	UPDATE	11	1	{"name": "Тест-writer", "origin": "***", "animal_id": 11, "birth_date": "2024-01-01", "segment_id": 1, "species_id": 1, "enclosure_id": 1, "health_status": "***"}	{"name": "Тест-аудит", "origin": "***", "animal_id": 11, "birth_date": "2024-01-01", "segment_id": 1, "species_id": 1, "enclosure_id": 1, "health_status": "***"}
3	2026-12-11 13:44:25.937641+07	postgres	app_writer	app	animals	DELETE	15	1	{"name": "Тест-JIT-1", "origin": "***", "animal_id": 15, "birth_date": "2024-01-01", "segment_id": 1, "species_id": 1, "enclosure_id": 1, "health_status": "***"}	\N
\.


--
-- TOC entry 5348 (class 0 OID 34008)
-- Dependencies: 260
-- Data for Name: row_change_log_archive; Type: TABLE DATA; Schema: audit; Owner: postgres
--

COPY audit.row_change_log_archive (log_id, change_time, login_role, actor_role, table_schema, table_name, operation, row_id, segment_id, old_data, new_data) FROM stdin;
2	2026-10-31 23:19:46.568651+07	postgres	app_writer	app	animals	UPDATE	11	1	{"name": "Тест-writer", "origin": "***", "animal_id": 11, "birth_date": "2024-01-01", "segment_id": 1, "species_id": 1, "archive_test": true, "enclosure_id": 1, "health_status": "***"}	{"name": "Тест-аудит", "origin": "***", "animal_id": 11, "birth_date": "2024-01-01", "segment_id": 1, "species_id": 1, "archive_test": true, "enclosure_id": 1, "health_status": "***"}
\.


--
-- TOC entry 5350 (class 0 OID 34028)
-- Dependencies: 262
-- Data for Name: temp_access_log; Type: TABLE DATA; Schema: audit; Owner: postgres
--

COPY audit.temp_access_log (request_id, request_time, caller_role, login_role, operation, expires_at, backend_pid, backend_start) FROM stdin;
2	2026-12-11 13:42:33.779083+07	app_writer	postgres	delete_animal	2026-12-11 13:43:33.779083+07	2388	2026-12-10 16:46:15.436571+07
3	2026-12-11 13:44:06.498244+07	app_writer	postgres	delete_animal	2026-12-11 13:45:06.498244+07	2388	2026-12-10 16:46:15.436571+07
\.


--
-- TOC entry 5319 (class 0 OID 33484)
-- Dependencies: 229
-- Data for Name: enclosure_types; Type: TABLE DATA; Schema: ref; Owner: app_owner
--

COPY ref.enclosure_types (type_id, type_name) FROM stdin;
1	Вольер
2	Аквариум
3	Террариум
4	Птичник
5	Загон
\.


--
-- TOC entry 5317 (class 0 OID 33471)
-- Dependencies: 227
-- Data for Name: products; Type: TABLE DATA; Schema: ref; Owner: app_owner
--

COPY ref.products (product_id, name, unit, calories_per_100g) FROM stdin;
1	Мясо говяжье	кг	250
2	Рыба	кг	120
3	Фрукты	кг	50
4	Овощи	кг	30
5	Сено	кг	200
6	Комбикорм	кг	300
7	Молоко	л	60
8	Яйца	шт	150
9	Орехи	кг	600
10	Зелень	кг	25
\.


--
-- TOC entry 5344 (class 0 OID 33847)
-- Dependencies: 254
-- Data for Name: segment; Type: TABLE DATA; Schema: ref; Owner: postgres
--

COPY ref.segment (segment_id, segment_name, description) FROM stdin;
1	Уход за животными	Уход за животными, вольеры, рационы и расписания кормления
2	Ветеринарная служба	Ветеринарные осмотры, диагнозы и лечение животных
3	Продажа билетов	Данные посетителей и информация о проданных билетах
4	Администрация и снабжение	Административные сотрудники и данные поставщиков
\.


--
-- TOC entry 5315 (class 0 OID 33457)
-- Dependencies: 225
-- Data for Name: species; Type: TABLE DATA; Schema: ref; Owner: app_owner
--

COPY ref.species (species_id, name, class, habitat) FROM stdin;
1	Африканский слон	Млекопитающие	Саванны Африки
2	Бенгальский тигр	Млекопитающие	Индия, Бангладеш
3	Жираф	Млекопитающие	Африканские саванны
4	Императорский пингвин	Птицы	Антарктида
5	Белый медведь	Млекопитающие	Арктика
6	Фламинго	Птицы	Тропические озёра
7	Горилла	Млекопитающие	Тропические леса Африки
8	Нильский крокодил	Рептилии	Реки Африки
9	Кенгуру	Млекопитающие	Австралия
10	Амурский тигр	Млекопитающие	Дальний Восток
\.


--
-- TOC entry 5345 (class 0 OID 33922)
-- Dependencies: 255
-- Data for Name: segment_access; Type: TABLE DATA; Schema: security; Owner: postgres
--

COPY security.segment_access (login_role, segment_id, actor_id) FROM stdin;
u_reader	1	1001
u_writer	1	1002
u_owner	4	1003
u_auditor	1	1004
app_reader	1	2001
app_writer	1	2002
app_owner	4	2003
auditor	1	2004
\.


--
-- TOC entry 5341 (class 0 OID 33714)
-- Dependencies: 251
-- Data for Name: ticket_webhooks; Type: TABLE DATA; Schema: stg; Owner: app_owner
--

COPY stg.ticket_webhooks (webhook_id, provider_name, payload, signature, received_at, is_verified) FROM stdin;
1	Сбербанк	{"ticket_id": 1, "sum": 500, "status": "success"}	sig_sber_001	2026-10-30 09:16:37.797956	t
2	Тинькофф	{"ticket_id": 2, "sum": 250, "status": "success"}	sig_tink_002	2026-10-30 09:16:37.797956	t
3	ЮKassa	{"ticket_id": 3, "sum": 1000, "status": "success"}	sig_yoo_003	2026-10-30 09:16:37.797956	t
4	Сбербанк	{"ticket_id": 4, "sum": 500, "status": "success"}	sig_sber_004	2026-10-30 09:16:37.797956	t
5	Тинькофф	{"ticket_id": 5, "sum": 500, "status": "failed"}	sig_tink_005	2026-10-30 09:16:37.797956	f
6	ЮKassa	{"ticket_id": 6, "sum": 250, "status": "success"}	sig_yoo_006	2026-10-30 09:16:37.797956	t
7	Сбербанк	{"ticket_id": 7, "sum": 500, "status": "success"}	sig_sber_007	2026-10-30 09:16:37.797956	t
8	Тинькофф	{"ticket_id": 8, "sum": 1000, "status": "success"}	sig_tink_008	2026-10-30 09:16:37.797956	t
9	ЮKassa	{"ticket_id": 9, "sum": 500, "status": "refund"}	sig_yoo_009	2026-10-30 09:16:37.797956	f
10	Сбербанк	{"ticket_id": 10, "sum": 250, "status": "success"}	sig_sber_010	2026-10-30 09:16:37.797956	t
\.


--
-- TOC entry 5435 (class 0 OID 0)
-- Dependencies: 232
-- Name: animals_animal_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.animals_animal_id_seq', 16, true);


--
-- TOC entry 5436 (class 0 OID 0)
-- Dependencies: 240
-- Name: diets_diet_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.diets_diet_id_seq', 26, true);


--
-- TOC entry 5437 (class 0 OID 0)
-- Dependencies: 234
-- Name: employees_employee_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.employees_employee_id_seq', 10, true);


--
-- TOC entry 5438 (class 0 OID 0)
-- Dependencies: 230
-- Name: enclosures_enclosure_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.enclosures_enclosure_id_seq', 10, true);


--
-- TOC entry 5439 (class 0 OID 0)
-- Dependencies: 242
-- Name: feeding_schedules_schedule_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.feeding_schedules_schedule_id_seq', 10, true);


--
-- TOC entry 5440 (class 0 OID 0)
-- Dependencies: 246
-- Name: suppliers_supplier_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.suppliers_supplier_id_seq', 10, true);


--
-- TOC entry 5441 (class 0 OID 0)
-- Dependencies: 238
-- Name: tickets_ticket_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.tickets_ticket_id_seq', 20030, true);


--
-- TOC entry 5442 (class 0 OID 0)
-- Dependencies: 244
-- Name: veterinary_records_record_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.veterinary_records_record_id_seq', 10, true);


--
-- TOC entry 5443 (class 0 OID 0)
-- Dependencies: 236
-- Name: visitors_visitor_id_seq; Type: SEQUENCE SET; Schema: app; Owner: app_owner
--

SELECT pg_catalog.setval('app.visitors_visitor_id_seq', 10, true);


--
-- TOC entry 5444 (class 0 OID 0)
-- Dependencies: 252
-- Name: function_calls_call_id_seq; Type: SEQUENCE SET; Schema: audit; Owner: app_owner
--

SELECT pg_catalog.setval('audit.function_calls_call_id_seq', 53, true);


--
-- TOC entry 5445 (class 0 OID 0)
-- Dependencies: 248
-- Name: login_log_log_id_seq; Type: SEQUENCE SET; Schema: audit; Owner: postgres
--

SELECT pg_catalog.setval('audit.login_log_log_id_seq', 85, true);


--
-- TOC entry 5446 (class 0 OID 0)
-- Dependencies: 258
-- Name: row_change_log_log_id_seq; Type: SEQUENCE SET; Schema: audit; Owner: postgres
--

SELECT pg_catalog.setval('audit.row_change_log_log_id_seq', 3, true);


--
-- TOC entry 5447 (class 0 OID 0)
-- Dependencies: 261
-- Name: temp_access_log_request_id_seq; Type: SEQUENCE SET; Schema: audit; Owner: postgres
--

SELECT pg_catalog.setval('audit.temp_access_log_request_id_seq', 3, true);


--
-- TOC entry 5448 (class 0 OID 0)
-- Dependencies: 228
-- Name: enclosure_types_type_id_seq; Type: SEQUENCE SET; Schema: ref; Owner: app_owner
--

SELECT pg_catalog.setval('ref.enclosure_types_type_id_seq', 5, true);


--
-- TOC entry 5449 (class 0 OID 0)
-- Dependencies: 226
-- Name: products_product_id_seq; Type: SEQUENCE SET; Schema: ref; Owner: app_owner
--

SELECT pg_catalog.setval('ref.products_product_id_seq', 10, true);


--
-- TOC entry 5450 (class 0 OID 0)
-- Dependencies: 224
-- Name: species_species_id_seq; Type: SEQUENCE SET; Schema: ref; Owner: app_owner
--

SELECT pg_catalog.setval('ref.species_species_id_seq', 10, true);


--
-- TOC entry 5451 (class 0 OID 0)
-- Dependencies: 250
-- Name: ticket_webhooks_webhook_id_seq; Type: SEQUENCE SET; Schema: stg; Owner: app_owner
--

SELECT pg_catalog.setval('stg.ticket_webhooks_webhook_id_seq', 10, true);


--
-- TOC entry 5030 (class 2606 OID 33520)
-- Name: animals animals_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.animals
    ADD CONSTRAINT animals_pkey PRIMARY KEY (animal_id);


--
-- TOC entry 5056 (class 2606 OID 33597)
-- Name: diets diets_animal_id_product_id_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets
    ADD CONSTRAINT diets_animal_id_product_id_key UNIQUE (animal_id, product_id);


--
-- TOC entry 5058 (class 2606 OID 33595)
-- Name: diets diets_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets
    ADD CONSTRAINT diets_pkey PRIMARY KEY (diet_id);


--
-- TOC entry 5036 (class 2606 OID 33547)
-- Name: employees employees_email_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees
    ADD CONSTRAINT employees_email_key UNIQUE (email);


--
-- TOC entry 5038 (class 2606 OID 33549)
-- Name: employees employees_passport_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees
    ADD CONSTRAINT employees_passport_key UNIQUE (passport);


--
-- TOC entry 5040 (class 2606 OID 33545)
-- Name: employees employees_phone_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees
    ADD CONSTRAINT employees_phone_key UNIQUE (phone);


--
-- TOC entry 5042 (class 2606 OID 33543)
-- Name: employees employees_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees
    ADD CONSTRAINT employees_pkey PRIMARY KEY (employee_id);


--
-- TOC entry 5027 (class 2606 OID 33503)
-- Name: enclosures enclosures_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.enclosures
    ADD CONSTRAINT enclosures_pkey PRIMARY KEY (enclosure_id);


--
-- TOC entry 5063 (class 2606 OID 33619)
-- Name: feeding_schedules feeding_schedules_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.feeding_schedules
    ADD CONSTRAINT feeding_schedules_pkey PRIMARY KEY (schedule_id);


--
-- TOC entry 5072 (class 2606 OID 33660)
-- Name: suppliers suppliers_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.suppliers
    ADD CONSTRAINT suppliers_pkey PRIMARY KEY (supplier_id);


--
-- TOC entry 5054 (class 2606 OID 33577)
-- Name: tickets tickets_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.tickets
    ADD CONSTRAINT tickets_pkey PRIMARY KEY (ticket_id);


--
-- TOC entry 5069 (class 2606 OID 33641)
-- Name: veterinary_records veterinary_records_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.veterinary_records
    ADD CONSTRAINT veterinary_records_pkey PRIMARY KEY (record_id);


--
-- TOC entry 5046 (class 2606 OID 33563)
-- Name: visitors visitors_email_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.visitors
    ADD CONSTRAINT visitors_email_key UNIQUE (email);


--
-- TOC entry 5048 (class 2606 OID 33561)
-- Name: visitors visitors_phone_key; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.visitors
    ADD CONSTRAINT visitors_phone_key UNIQUE (phone);


--
-- TOC entry 5050 (class 2606 OID 33559)
-- Name: visitors visitors_pkey; Type: CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.visitors
    ADD CONSTRAINT visitors_pkey PRIMARY KEY (visitor_id);


--
-- TOC entry 5078 (class 2606 OID 33810)
-- Name: function_calls function_calls_pkey; Type: CONSTRAINT; Schema: audit; Owner: app_owner
--

ALTER TABLE ONLY audit.function_calls
    ADD CONSTRAINT function_calls_pkey PRIMARY KEY (call_id);


--
-- TOC entry 5074 (class 2606 OID 33711)
-- Name: login_log login_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: postgres
--

ALTER TABLE ONLY audit.login_log
    ADD CONSTRAINT login_log_pkey PRIMARY KEY (log_id);


--
-- TOC entry 5090 (class 2606 OID 34025)
-- Name: row_change_log_archive row_change_log_archive_pkey; Type: CONSTRAINT; Schema: audit; Owner: postgres
--

ALTER TABLE ONLY audit.row_change_log_archive
    ADD CONSTRAINT row_change_log_archive_pkey PRIMARY KEY (log_id);


--
-- TOC entry 5088 (class 2606 OID 34001)
-- Name: row_change_log row_change_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: postgres
--

ALTER TABLE ONLY audit.row_change_log
    ADD CONSTRAINT row_change_log_pkey PRIMARY KEY (log_id);


--
-- TOC entry 5093 (class 2606 OID 34044)
-- Name: temp_access_log temp_access_log_pkey; Type: CONSTRAINT; Schema: audit; Owner: postgres
--

ALTER TABLE ONLY audit.temp_access_log
    ADD CONSTRAINT temp_access_log_pkey PRIMARY KEY (request_id);


--
-- TOC entry 5023 (class 2606 OID 33491)
-- Name: enclosure_types enclosure_types_pkey; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.enclosure_types
    ADD CONSTRAINT enclosure_types_pkey PRIMARY KEY (type_id);


--
-- TOC entry 5025 (class 2606 OID 33493)
-- Name: enclosure_types enclosure_types_type_name_key; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.enclosure_types
    ADD CONSTRAINT enclosure_types_type_name_key UNIQUE (type_name);


--
-- TOC entry 5019 (class 2606 OID 33482)
-- Name: products products_name_key; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.products
    ADD CONSTRAINT products_name_key UNIQUE (name);


--
-- TOC entry 5021 (class 2606 OID 33480)
-- Name: products products_pkey; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (product_id);


--
-- TOC entry 5080 (class 2606 OID 33855)
-- Name: segment segment_pkey; Type: CONSTRAINT; Schema: ref; Owner: postgres
--

ALTER TABLE ONLY ref.segment
    ADD CONSTRAINT segment_pkey PRIMARY KEY (segment_id);


--
-- TOC entry 5082 (class 2606 OID 33857)
-- Name: segment segment_segment_name_key; Type: CONSTRAINT; Schema: ref; Owner: postgres
--

ALTER TABLE ONLY ref.segment
    ADD CONSTRAINT segment_segment_name_key UNIQUE (segment_name);


--
-- TOC entry 5015 (class 2606 OID 33469)
-- Name: species species_name_key; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.species
    ADD CONSTRAINT species_name_key UNIQUE (name);


--
-- TOC entry 5017 (class 2606 OID 33467)
-- Name: species species_pkey; Type: CONSTRAINT; Schema: ref; Owner: app_owner
--

ALTER TABLE ONLY ref.species
    ADD CONSTRAINT species_pkey PRIMARY KEY (species_id);


--
-- TOC entry 5084 (class 2606 OID 33931)
-- Name: segment_access segment_access_actor_id_key; Type: CONSTRAINT; Schema: security; Owner: postgres
--

ALTER TABLE ONLY security.segment_access
    ADD CONSTRAINT segment_access_actor_id_key UNIQUE (actor_id);


--
-- TOC entry 5086 (class 2606 OID 33929)
-- Name: segment_access segment_access_pkey; Type: CONSTRAINT; Schema: security; Owner: postgres
--

ALTER TABLE ONLY security.segment_access
    ADD CONSTRAINT segment_access_pkey PRIMARY KEY (login_role);


--
-- TOC entry 5076 (class 2606 OID 33729)
-- Name: ticket_webhooks ticket_webhooks_pkey; Type: CONSTRAINT; Schema: stg; Owner: app_owner
--

ALTER TABLE ONLY stg.ticket_webhooks
    ADD CONSTRAINT ticket_webhooks_pkey PRIMARY KEY (webhook_id);


--
-- TOC entry 5031 (class 1259 OID 33662)
-- Name: idx_animals_enclosure; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_animals_enclosure ON app.animals USING btree (enclosure_id);


--
-- TOC entry 5032 (class 1259 OID 33912)
-- Name: idx_animals_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_animals_segment ON app.animals USING btree (segment_id, enclosure_id);


--
-- TOC entry 5033 (class 1259 OID 34007)
-- Name: idx_animals_segment_health; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_animals_segment_health ON app.animals USING btree (segment_id, health_status);


--
-- TOC entry 5034 (class 1259 OID 33661)
-- Name: idx_animals_species; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_animals_species ON app.animals USING btree (species_id);


--
-- TOC entry 5059 (class 1259 OID 33663)
-- Name: idx_diets_animal; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_diets_animal ON app.diets USING btree (animal_id);


--
-- TOC entry 5060 (class 1259 OID 33664)
-- Name: idx_diets_product; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_diets_product ON app.diets USING btree (product_id);


--
-- TOC entry 5061 (class 1259 OID 33914)
-- Name: idx_diets_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_diets_segment ON app.diets USING btree (segment_id, animal_id);


--
-- TOC entry 5043 (class 1259 OID 33917)
-- Name: idx_employees_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_employees_segment ON app.employees USING btree (segment_id);


--
-- TOC entry 5028 (class 1259 OID 33913)
-- Name: idx_enclosures_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_enclosures_segment ON app.enclosures USING btree (segment_id);


--
-- TOC entry 5064 (class 1259 OID 33666)
-- Name: idx_feeding_animal; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_feeding_animal ON app.feeding_schedules USING btree (animal_id);


--
-- TOC entry 5065 (class 1259 OID 33915)
-- Name: idx_feeding_schedules_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_feeding_schedules_segment ON app.feeding_schedules USING btree (segment_id, animal_id, employee_id);


--
-- TOC entry 5070 (class 1259 OID 33920)
-- Name: idx_suppliers_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_suppliers_segment ON app.suppliers USING btree (segment_id);


--
-- TOC entry 5051 (class 1259 OID 33919)
-- Name: idx_tickets_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_tickets_segment ON app.tickets USING btree (segment_id, visitor_id);


--
-- TOC entry 5052 (class 1259 OID 33667)
-- Name: idx_tickets_visitor; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_tickets_visitor ON app.tickets USING btree (visitor_id);


--
-- TOC entry 5066 (class 1259 OID 33665)
-- Name: idx_vet_records_animal; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_vet_records_animal ON app.veterinary_records USING btree (animal_id);


--
-- TOC entry 5067 (class 1259 OID 33916)
-- Name: idx_veterinary_records_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_veterinary_records_segment ON app.veterinary_records USING btree (segment_id, animal_id, vet_id);


--
-- TOC entry 5044 (class 1259 OID 33918)
-- Name: idx_visitors_segment; Type: INDEX; Schema: app; Owner: app_owner
--

CREATE INDEX idx_visitors_segment ON app.visitors USING btree (segment_id);


--
-- TOC entry 5091 (class 1259 OID 34045)
-- Name: temp_access_log_login_role_backend_pid_expires_at_idx; Type: INDEX; Schema: audit; Owner: postgres
--

CREATE INDEX temp_access_log_login_role_backend_pid_expires_at_idx ON audit.temp_access_log USING btree (login_role, backend_pid, expires_at);


--
-- TOC entry 5114 (class 2620 OID 34050)
-- Name: animals jit_delete_row; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER jit_delete_row BEFORE DELETE ON app.animals FOR EACH ROW EXECUTE FUNCTION security.guard_temp_delete();


--
-- TOC entry 5115 (class 2620 OID 34049)
-- Name: animals jit_delete_statement; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER jit_delete_statement BEFORE DELETE ON app.animals FOR EACH STATEMENT EXECUTE FUNCTION security.guard_temp_delete();


--
-- TOC entry 5116 (class 2620 OID 34004)
-- Name: animals trg_audit_animals; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_audit_animals AFTER DELETE OR UPDATE ON app.animals FOR EACH ROW EXECUTE FUNCTION audit.log_row_change();


--
-- TOC entry 5117 (class 2620 OID 34005)
-- Name: employees trg_audit_employees; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_audit_employees AFTER DELETE OR UPDATE ON app.employees FOR EACH ROW EXECUTE FUNCTION audit.log_row_change();


--
-- TOC entry 5118 (class 2620 OID 34006)
-- Name: veterinary_records trg_audit_veterinary_records; Type: TRIGGER; Schema: app; Owner: app_owner
--

CREATE TRIGGER trg_audit_veterinary_records AFTER DELETE OR UPDATE ON app.veterinary_records FOR EACH ROW EXECUTE FUNCTION audit.log_row_change();


--
-- TOC entry 5096 (class 2606 OID 33526)
-- Name: animals animals_enclosure_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.animals
    ADD CONSTRAINT animals_enclosure_id_fkey FOREIGN KEY (enclosure_id) REFERENCES app.enclosures(enclosure_id) ON DELETE SET NULL;


--
-- TOC entry 5097 (class 2606 OID 33521)
-- Name: animals animals_species_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.animals
    ADD CONSTRAINT animals_species_id_fkey FOREIGN KEY (species_id) REFERENCES ref.species(species_id) ON DELETE RESTRICT;


--
-- TOC entry 5103 (class 2606 OID 33598)
-- Name: diets diets_animal_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets
    ADD CONSTRAINT diets_animal_id_fkey FOREIGN KEY (animal_id) REFERENCES app.animals(animal_id) ON DELETE CASCADE;


--
-- TOC entry 5104 (class 2606 OID 33603)
-- Name: diets diets_product_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets
    ADD CONSTRAINT diets_product_id_fkey FOREIGN KEY (product_id) REFERENCES ref.products(product_id) ON DELETE RESTRICT;


--
-- TOC entry 5094 (class 2606 OID 33504)
-- Name: enclosures enclosures_type_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.enclosures
    ADD CONSTRAINT enclosures_type_id_fkey FOREIGN KEY (type_id) REFERENCES ref.enclosure_types(type_id) ON DELETE SET NULL;


--
-- TOC entry 5106 (class 2606 OID 33620)
-- Name: feeding_schedules feeding_schedules_animal_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.feeding_schedules
    ADD CONSTRAINT feeding_schedules_animal_id_fkey FOREIGN KEY (animal_id) REFERENCES app.animals(animal_id) ON DELETE CASCADE;


--
-- TOC entry 5107 (class 2606 OID 33625)
-- Name: feeding_schedules feeding_schedules_employee_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.feeding_schedules
    ADD CONSTRAINT feeding_schedules_employee_id_fkey FOREIGN KEY (employee_id) REFERENCES app.employees(employee_id) ON DELETE SET NULL;


--
-- TOC entry 5098 (class 2606 OID 33859)
-- Name: animals fk_animals_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.animals
    ADD CONSTRAINT fk_animals_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5105 (class 2606 OID 33871)
-- Name: diets fk_diets_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.diets
    ADD CONSTRAINT fk_diets_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5099 (class 2606 OID 33889)
-- Name: employees fk_employees_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.employees
    ADD CONSTRAINT fk_employees_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5095 (class 2606 OID 33865)
-- Name: enclosures fk_enclosures_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.enclosures
    ADD CONSTRAINT fk_enclosures_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5108 (class 2606 OID 33877)
-- Name: feeding_schedules fk_feeding_schedules_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.feeding_schedules
    ADD CONSTRAINT fk_feeding_schedules_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5112 (class 2606 OID 33907)
-- Name: suppliers fk_suppliers_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.suppliers
    ADD CONSTRAINT fk_suppliers_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5101 (class 2606 OID 33901)
-- Name: tickets fk_tickets_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.tickets
    ADD CONSTRAINT fk_tickets_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5109 (class 2606 OID 33883)
-- Name: veterinary_records fk_veterinary_records_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.veterinary_records
    ADD CONSTRAINT fk_veterinary_records_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5100 (class 2606 OID 33895)
-- Name: visitors fk_visitors_segment; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.visitors
    ADD CONSTRAINT fk_visitors_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5102 (class 2606 OID 33578)
-- Name: tickets tickets_visitor_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.tickets
    ADD CONSTRAINT tickets_visitor_id_fkey FOREIGN KEY (visitor_id) REFERENCES app.visitors(visitor_id) ON DELETE CASCADE;


--
-- TOC entry 5110 (class 2606 OID 33642)
-- Name: veterinary_records veterinary_records_animal_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.veterinary_records
    ADD CONSTRAINT veterinary_records_animal_id_fkey FOREIGN KEY (animal_id) REFERENCES app.animals(animal_id) ON DELETE CASCADE;


--
-- TOC entry 5111 (class 2606 OID 33647)
-- Name: veterinary_records veterinary_records_vet_id_fkey; Type: FK CONSTRAINT; Schema: app; Owner: app_owner
--

ALTER TABLE ONLY app.veterinary_records
    ADD CONSTRAINT veterinary_records_vet_id_fkey FOREIGN KEY (vet_id) REFERENCES app.employees(employee_id) ON DELETE SET NULL;


--
-- TOC entry 5113 (class 2606 OID 33932)
-- Name: segment_access fk_segment_access_segment; Type: FK CONSTRAINT; Schema: security; Owner: postgres
--

ALTER TABLE ONLY security.segment_access
    ADD CONSTRAINT fk_segment_access_segment FOREIGN KEY (segment_id) REFERENCES ref.segment(segment_id);


--
-- TOC entry 5269 (class 0 OID 33510)
-- Dependencies: 233
-- Name: animals; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.animals ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5273 (class 0 OID 33584)
-- Dependencies: 241
-- Name: diets; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.diets ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5270 (class 0 OID 33532)
-- Dependencies: 235
-- Name: employees; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.employees ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5268 (class 0 OID 33495)
-- Dependencies: 231
-- Name: enclosures; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.enclosures ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5274 (class 0 OID 33609)
-- Dependencies: 243
-- Name: feeding_schedules; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.feeding_schedules ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5313 (class 3256 OID 34051)
-- Name: animals jit_writer_segment; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY jit_writer_segment ON app.animals AS RESTRICTIVE FOR DELETE TO app_writer USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5280 (class 3256 OID 33942)
-- Name: animals rls_delete_animals; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_animals ON app.animals FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5288 (class 3256 OID 33950)
-- Name: diets rls_delete_diets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_diets ON app.diets FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5300 (class 3256 OID 33962)
-- Name: employees rls_delete_employees; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_employees ON app.employees FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5284 (class 3256 OID 33946)
-- Name: enclosures rls_delete_enclosures; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_enclosures ON app.enclosures FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5292 (class 3256 OID 33954)
-- Name: feeding_schedules rls_delete_feeding_schedules; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_feeding_schedules ON app.feeding_schedules FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5312 (class 3256 OID 33974)
-- Name: suppliers rls_delete_suppliers; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_suppliers ON app.suppliers FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5308 (class 3256 OID 33970)
-- Name: tickets rls_delete_tickets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_tickets ON app.tickets FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5296 (class 3256 OID 33958)
-- Name: veterinary_records rls_delete_veterinary_records; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_veterinary_records ON app.veterinary_records FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5304 (class 3256 OID 33966)
-- Name: visitors rls_delete_visitors; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_delete_visitors ON app.visitors FOR DELETE USING ((segment_id = security.current_segment_id()));


--
-- TOC entry 5278 (class 3256 OID 33940)
-- Name: animals rls_insert_animals; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_animals ON app.animals FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5286 (class 3256 OID 33948)
-- Name: diets rls_insert_diets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_diets ON app.diets FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5298 (class 3256 OID 33960)
-- Name: employees rls_insert_employees; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_employees ON app.employees FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5282 (class 3256 OID 33944)
-- Name: enclosures rls_insert_enclosures; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_enclosures ON app.enclosures FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5290 (class 3256 OID 33952)
-- Name: feeding_schedules rls_insert_feeding_schedules; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_feeding_schedules ON app.feeding_schedules FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5310 (class 3256 OID 33972)
-- Name: suppliers rls_insert_suppliers; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_suppliers ON app.suppliers FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5306 (class 3256 OID 33968)
-- Name: tickets rls_insert_tickets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_tickets ON app.tickets FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5294 (class 3256 OID 33956)
-- Name: veterinary_records rls_insert_veterinary_records; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_veterinary_records ON app.veterinary_records FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5302 (class 3256 OID 33964)
-- Name: visitors rls_insert_visitors; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_insert_visitors ON app.visitors FOR INSERT WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5277 (class 3256 OID 33939)
-- Name: animals rls_select_animals; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_animals ON app.animals FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5285 (class 3256 OID 33947)
-- Name: diets rls_select_diets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_diets ON app.diets FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5297 (class 3256 OID 33959)
-- Name: employees rls_select_employees; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_employees ON app.employees FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5281 (class 3256 OID 33943)
-- Name: enclosures rls_select_enclosures; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_enclosures ON app.enclosures FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5289 (class 3256 OID 33951)
-- Name: feeding_schedules rls_select_feeding_schedules; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_feeding_schedules ON app.feeding_schedules FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5309 (class 3256 OID 33971)
-- Name: suppliers rls_select_suppliers; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_suppliers ON app.suppliers FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5305 (class 3256 OID 33967)
-- Name: tickets rls_select_tickets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_tickets ON app.tickets FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5293 (class 3256 OID 33955)
-- Name: veterinary_records rls_select_veterinary_records; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_veterinary_records ON app.veterinary_records FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5301 (class 3256 OID 33963)
-- Name: visitors rls_select_visitors; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_select_visitors ON app.visitors FOR SELECT USING (((CURRENT_USER = 'auditor'::name) OR (segment_id = security.current_segment_id())));


--
-- TOC entry 5279 (class 3256 OID 33941)
-- Name: animals rls_update_animals; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_animals ON app.animals FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5287 (class 3256 OID 33949)
-- Name: diets rls_update_diets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_diets ON app.diets FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5299 (class 3256 OID 33961)
-- Name: employees rls_update_employees; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_employees ON app.employees FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5283 (class 3256 OID 33945)
-- Name: enclosures rls_update_enclosures; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_enclosures ON app.enclosures FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5291 (class 3256 OID 33953)
-- Name: feeding_schedules rls_update_feeding_schedules; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_feeding_schedules ON app.feeding_schedules FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5311 (class 3256 OID 33973)
-- Name: suppliers rls_update_suppliers; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_suppliers ON app.suppliers FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5307 (class 3256 OID 33969)
-- Name: tickets rls_update_tickets; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_tickets ON app.tickets FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5295 (class 3256 OID 33957)
-- Name: veterinary_records rls_update_veterinary_records; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_veterinary_records ON app.veterinary_records FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5303 (class 3256 OID 33965)
-- Name: visitors rls_update_visitors; Type: POLICY; Schema: app; Owner: app_owner
--

CREATE POLICY rls_update_visitors ON app.visitors FOR UPDATE USING ((segment_id = security.current_segment_id())) WITH CHECK ((segment_id = security.current_segment_id()));


--
-- TOC entry 5276 (class 0 OID 33653)
-- Dependencies: 247
-- Name: suppliers; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.suppliers ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5272 (class 0 OID 33565)
-- Dependencies: 239
-- Name: tickets; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.tickets ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5275 (class 0 OID 33631)
-- Dependencies: 245
-- Name: veterinary_records; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.veterinary_records ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5271 (class 0 OID 33551)
-- Dependencies: 237
-- Name: visitors; Type: ROW SECURITY; Schema: app; Owner: app_owner
--

ALTER TABLE app.visitors ENABLE ROW LEVEL SECURITY;

--
-- TOC entry 5356 (class 0 OID 0)
-- Dependencies: 6
-- Name: SCHEMA app; Type: ACL; Schema: -; Owner: app_owner
--

GRANT USAGE ON SCHEMA app TO app_reader;
GRANT USAGE ON SCHEMA app TO app_writer;
GRANT CREATE ON SCHEMA app TO ddl_admin;
GRANT USAGE ON SCHEMA app TO auditor;
GRANT USAGE ON SCHEMA app TO zoo_jit_owner;


--
-- TOC entry 5357 (class 0 OID 0)
-- Dependencies: 5
-- Name: SCHEMA audit; Type: ACL; Schema: -; Owner: app_owner
--

REVOKE ALL ON SCHEMA audit FROM app_owner;
GRANT USAGE ON SCHEMA audit TO app_owner;
GRANT USAGE ON SCHEMA audit TO auditor;
GRANT CREATE ON SCHEMA audit TO ddl_admin;
GRANT ALL ON SCHEMA audit TO postgres;
GRANT USAGE ON SCHEMA audit TO zoo_jit_owner;


--
-- TOC entry 5358 (class 0 OID 0)
-- Dependencies: 8
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

REVOKE USAGE ON SCHEMA public FROM PUBLIC;


--
-- TOC entry 5359 (class 0 OID 0)
-- Dependencies: 10
-- Name: SCHEMA ref; Type: ACL; Schema: -; Owner: app_owner
--

GRANT USAGE ON SCHEMA ref TO app_reader;
GRANT USAGE ON SCHEMA ref TO app_writer;
GRANT CREATE ON SCHEMA ref TO ddl_admin;


--
-- TOC entry 5360 (class 0 OID 0)
-- Dependencies: 7
-- Name: SCHEMA security; Type: ACL; Schema: -; Owner: postgres
--

GRANT USAGE ON SCHEMA security TO app_reader;
GRANT USAGE ON SCHEMA security TO app_writer;
GRANT USAGE ON SCHEMA security TO app_owner;
GRANT USAGE ON SCHEMA security TO auditor;
GRANT USAGE ON SCHEMA security TO zoo_jit_owner;


--
-- TOC entry 5361 (class 0 OID 0)
-- Dependencies: 9
-- Name: SCHEMA stg; Type: ACL; Schema: -; Owner: app_owner
--

GRANT CREATE ON SCHEMA stg TO ddl_admin;


--
-- TOC entry 5362 (class 0 OID 0)
-- Dependencies: 285
-- Name: FUNCTION request_temp_privilege(operation_name text, duration_min integer); Type: ACL; Schema: app; Owner: zoo_jit_owner
--

REVOKE ALL ON FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) FROM PUBLIC;
GRANT ALL ON FUNCTION app.request_temp_privilege(operation_name text, duration_min integer) TO app_writer;


--
-- TOC entry 5363 (class 0 OID 0)
-- Dependencies: 276
-- Name: FUNCTION safe_add_diet(p_animal_id integer, p_product_id integer, p_quantity numeric); Type: ACL; Schema: app; Owner: app_owner
--

REVOKE ALL ON FUNCTION app.safe_add_diet(p_animal_id integer, p_product_id integer, p_quantity numeric) FROM PUBLIC;
GRANT ALL ON FUNCTION app.safe_add_diet(p_animal_id integer, p_product_id integer, p_quantity numeric) TO app_writer;


--
-- TOC entry 5364 (class 0 OID 0)
-- Dependencies: 278
-- Name: FUNCTION safe_sell_ticket(p_visitor_id integer, p_price numeric, p_type character varying); Type: ACL; Schema: app; Owner: app_owner
--

GRANT ALL ON FUNCTION app.safe_sell_ticket(p_visitor_id integer, p_price numeric, p_type character varying) TO app_writer;
GRANT ALL ON FUNCTION app.safe_sell_ticket(p_visitor_id integer, p_price numeric, p_type character varying) TO app_reader;


--
-- TOC entry 5365 (class 0 OID 0)
-- Dependencies: 279
-- Name: FUNCTION safe_update_animal_health(p_animal_id integer, p_new_status character varying); Type: ACL; Schema: app; Owner: app_owner
--

REVOKE ALL ON FUNCTION app.safe_update_animal_health(p_animal_id integer, p_new_status character varying) FROM PUBLIC;
GRANT ALL ON FUNCTION app.safe_update_animal_health(p_animal_id integer, p_new_status character varying) TO app_writer;


--
-- TOC entry 5366 (class 0 OID 0)
-- Dependencies: 283
-- Name: FUNCTION backup_audit_logs(days_interval integer); Type: ACL; Schema: audit; Owner: postgres
--

REVOKE ALL ON FUNCTION audit.backup_audit_logs(days_interval integer) FROM PUBLIC;


--
-- TOC entry 5367 (class 0 OID 0)
-- Dependencies: 263
-- Name: FUNCTION log_connection(); Type: ACL; Schema: audit; Owner: postgres
--

REVOKE ALL ON FUNCTION audit.log_connection() FROM PUBLIC;
GRANT ALL ON FUNCTION audit.log_connection() TO security_admin;


--
-- TOC entry 5368 (class 0 OID 0)
-- Dependencies: 282
-- Name: FUNCTION log_row_change(); Type: ACL; Schema: audit; Owner: postgres
--

REVOKE ALL ON FUNCTION audit.log_row_change() FROM PUBLIC;


--
-- TOC entry 5369 (class 0 OID 0)
-- Dependencies: 281
-- Name: FUNCTION mask_row_data(p_table_name text, p_data jsonb); Type: ACL; Schema: audit; Owner: postgres
--

REVOKE ALL ON FUNCTION audit.mask_row_data(p_table_name text, p_data jsonb) FROM PUBLIC;


--
-- TOC entry 5370 (class 0 OID 0)
-- Dependencies: 275
-- Name: FUNCTION current_segment_id(); Type: ACL; Schema: security; Owner: postgres
--

REVOKE ALL ON FUNCTION security.current_segment_id() FROM PUBLIC;
GRANT ALL ON FUNCTION security.current_segment_id() TO app_reader;
GRANT ALL ON FUNCTION security.current_segment_id() TO app_writer;
GRANT ALL ON FUNCTION security.current_segment_id() TO app_owner;
GRANT ALL ON FUNCTION security.current_segment_id() TO auditor;


--
-- TOC entry 5371 (class 0 OID 0)
-- Dependencies: 284
-- Name: FUNCTION guard_temp_delete(); Type: ACL; Schema: security; Owner: zoo_jit_owner
--

REVOKE ALL ON FUNCTION security.guard_temp_delete() FROM PUBLIC;


--
-- TOC entry 5372 (class 0 OID 0)
-- Dependencies: 280
-- Name: FUNCTION set_session_ctx(p_segment_id integer, p_actor_id integer); Type: ACL; Schema: security; Owner: postgres
--

REVOKE ALL ON FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) FROM PUBLIC;
GRANT ALL ON FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_reader;
GRANT ALL ON FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_writer;
GRANT ALL ON FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) TO app_owner;
GRANT ALL ON FUNCTION security.set_session_ctx(p_segment_id integer, p_actor_id integer) TO auditor;


--
-- TOC entry 5373 (class 0 OID 0)
-- Dependencies: 233
-- Name: TABLE animals; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.animals TO app_reader;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.animals TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.animals TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.animals TO dml_admin;
GRANT SELECT ON TABLE app.animals TO auditor;


--
-- TOC entry 5375 (class 0 OID 0)
-- Dependencies: 232
-- Name: SEQUENCE animals_animal_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.animals_animal_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.animals_animal_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.animals_animal_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.animals_animal_id_seq TO ddl_admin;


--
-- TOC entry 5376 (class 0 OID 0)
-- Dependencies: 241
-- Name: TABLE diets; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.diets TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.diets TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.diets TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.diets TO dml_admin;
GRANT SELECT ON TABLE app.diets TO auditor;


--
-- TOC entry 5378 (class 0 OID 0)
-- Dependencies: 240
-- Name: SEQUENCE diets_diet_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.diets_diet_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.diets_diet_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.diets_diet_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.diets_diet_id_seq TO ddl_admin;


--
-- TOC entry 5379 (class 0 OID 0)
-- Dependencies: 235
-- Name: TABLE employees; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.employees TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.employees TO dml_admin;
GRANT SELECT ON TABLE app.employees TO auditor;


--
-- TOC entry 5380 (class 0 OID 0)
-- Dependencies: 235 5379
-- Name: COLUMN employees.employee_id; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(employee_id) ON TABLE app.employees TO app_reader;
GRANT SELECT(employee_id) ON TABLE app.employees TO app_writer;


--
-- TOC entry 5381 (class 0 OID 0)
-- Dependencies: 235 5379
-- Name: COLUMN employees.first_name; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(first_name) ON TABLE app.employees TO app_reader;
GRANT SELECT(first_name) ON TABLE app.employees TO app_writer;


--
-- TOC entry 5382 (class 0 OID 0)
-- Dependencies: 235 5379
-- Name: COLUMN employees.last_name; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(last_name) ON TABLE app.employees TO app_reader;
GRANT SELECT(last_name) ON TABLE app.employees TO app_writer;


--
-- TOC entry 5383 (class 0 OID 0)
-- Dependencies: 235 5379
-- Name: COLUMN employees."position"; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT("position") ON TABLE app.employees TO app_reader;
GRANT SELECT("position") ON TABLE app.employees TO app_writer;


--
-- TOC entry 5384 (class 0 OID 0)
-- Dependencies: 235 5379
-- Name: COLUMN employees.hire_date; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(hire_date) ON TABLE app.employees TO app_reader;
GRANT SELECT(hire_date) ON TABLE app.employees TO app_writer;


--
-- TOC entry 5386 (class 0 OID 0)
-- Dependencies: 234
-- Name: SEQUENCE employees_employee_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.employees_employee_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.employees_employee_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.employees_employee_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.employees_employee_id_seq TO ddl_admin;


--
-- TOC entry 5387 (class 0 OID 0)
-- Dependencies: 231
-- Name: TABLE enclosures; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.enclosures TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.enclosures TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.enclosures TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.enclosures TO dml_admin;
GRANT SELECT ON TABLE app.enclosures TO auditor;


--
-- TOC entry 5389 (class 0 OID 0)
-- Dependencies: 230
-- Name: SEQUENCE enclosures_enclosure_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.enclosures_enclosure_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.enclosures_enclosure_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.enclosures_enclosure_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.enclosures_enclosure_id_seq TO ddl_admin;


--
-- TOC entry 5390 (class 0 OID 0)
-- Dependencies: 243
-- Name: TABLE feeding_schedules; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.feeding_schedules TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.feeding_schedules TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.feeding_schedules TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.feeding_schedules TO dml_admin;
GRANT SELECT ON TABLE app.feeding_schedules TO auditor;


--
-- TOC entry 5392 (class 0 OID 0)
-- Dependencies: 242
-- Name: SEQUENCE feeding_schedules_schedule_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.feeding_schedules_schedule_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.feeding_schedules_schedule_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.feeding_schedules_schedule_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.feeding_schedules_schedule_id_seq TO ddl_admin;


--
-- TOC entry 5393 (class 0 OID 0)
-- Dependencies: 247
-- Name: TABLE suppliers; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.suppliers TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.suppliers TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.suppliers TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.suppliers TO dml_admin;
GRANT SELECT ON TABLE app.suppliers TO auditor;


--
-- TOC entry 5395 (class 0 OID 0)
-- Dependencies: 246
-- Name: SEQUENCE suppliers_supplier_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.suppliers_supplier_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.suppliers_supplier_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.suppliers_supplier_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.suppliers_supplier_id_seq TO ddl_admin;


--
-- TOC entry 5396 (class 0 OID 0)
-- Dependencies: 239
-- Name: TABLE tickets; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.tickets TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.tickets TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.tickets TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.tickets TO dml_admin;
GRANT SELECT ON TABLE app.tickets TO auditor;


--
-- TOC entry 5397 (class 0 OID 0)
-- Dependencies: 239 5396
-- Name: COLUMN tickets.ticket_id; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(ticket_id) ON TABLE app.tickets TO app_reader;
GRANT SELECT(ticket_id) ON TABLE app.tickets TO app_writer;


--
-- TOC entry 5398 (class 0 OID 0)
-- Dependencies: 239 5396
-- Name: COLUMN tickets.visitor_id; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(visitor_id) ON TABLE app.tickets TO app_reader;
GRANT SELECT(visitor_id) ON TABLE app.tickets TO app_writer;


--
-- TOC entry 5399 (class 0 OID 0)
-- Dependencies: 239 5396
-- Name: COLUMN tickets.visit_date; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(visit_date) ON TABLE app.tickets TO app_reader;
GRANT SELECT(visit_date) ON TABLE app.tickets TO app_writer;


--
-- TOC entry 5400 (class 0 OID 0)
-- Dependencies: 239 5396
-- Name: COLUMN tickets.price; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(price) ON TABLE app.tickets TO app_reader;
GRANT SELECT(price) ON TABLE app.tickets TO app_writer;


--
-- TOC entry 5401 (class 0 OID 0)
-- Dependencies: 239 5396
-- Name: COLUMN tickets.ticket_type; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(ticket_type) ON TABLE app.tickets TO app_reader;
GRANT SELECT(ticket_type) ON TABLE app.tickets TO app_writer;


--
-- TOC entry 5403 (class 0 OID 0)
-- Dependencies: 238
-- Name: SEQUENCE tickets_ticket_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.tickets_ticket_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.tickets_ticket_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.tickets_ticket_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.tickets_ticket_id_seq TO ddl_admin;


--
-- TOC entry 5404 (class 0 OID 0)
-- Dependencies: 257
-- Name: TABLE v_animals_report; Type: ACL; Schema: app; Owner: postgres
--

GRANT SELECT ON TABLE app.v_animals_report TO app_reader;
GRANT SELECT ON TABLE app.v_animals_report TO app_writer;
GRANT SELECT ON TABLE app.v_animals_report TO auditor;


--
-- TOC entry 5405 (class 0 OID 0)
-- Dependencies: 256
-- Name: TABLE v_animals_work; Type: ACL; Schema: app; Owner: postgres
--

GRANT SELECT ON TABLE app.v_animals_work TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.v_animals_work TO app_writer;


--
-- TOC entry 5406 (class 0 OID 0)
-- Dependencies: 245
-- Name: TABLE veterinary_records; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT ON TABLE app.veterinary_records TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE app.veterinary_records TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.veterinary_records TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.veterinary_records TO dml_admin;
GRANT SELECT ON TABLE app.veterinary_records TO auditor;


--
-- TOC entry 5408 (class 0 OID 0)
-- Dependencies: 244
-- Name: SEQUENCE veterinary_records_record_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.veterinary_records_record_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.veterinary_records_record_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.veterinary_records_record_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.veterinary_records_record_id_seq TO ddl_admin;


--
-- TOC entry 5409 (class 0 OID 0)
-- Dependencies: 237
-- Name: TABLE visitors; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE app.visitors TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE app.visitors TO dml_admin;
GRANT SELECT ON TABLE app.visitors TO auditor;


--
-- TOC entry 5410 (class 0 OID 0)
-- Dependencies: 237 5409
-- Name: COLUMN visitors.visitor_id; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT(visitor_id) ON TABLE app.visitors TO app_reader;
GRANT SELECT(visitor_id) ON TABLE app.visitors TO app_writer;


--
-- TOC entry 5412 (class 0 OID 0)
-- Dependencies: 236
-- Name: SEQUENCE visitors_visitor_id_seq; Type: ACL; Schema: app; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE app.visitors_visitor_id_seq TO app_reader;
GRANT ALL ON SEQUENCE app.visitors_visitor_id_seq TO app_writer;
GRANT ALL ON SEQUENCE app.visitors_visitor_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE app.visitors_visitor_id_seq TO ddl_admin;


--
-- TOC entry 5413 (class 0 OID 0)
-- Dependencies: 253
-- Name: TABLE function_calls; Type: ACL; Schema: audit; Owner: app_owner
--

GRANT SELECT ON TABLE audit.function_calls TO auditor;


--
-- TOC entry 5415 (class 0 OID 0)
-- Dependencies: 252
-- Name: SEQUENCE function_calls_call_id_seq; Type: ACL; Schema: audit; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE audit.function_calls_call_id_seq TO auditor;


--
-- TOC entry 5416 (class 0 OID 0)
-- Dependencies: 249
-- Name: TABLE login_log; Type: ACL; Schema: audit; Owner: postgres
--

GRANT SELECT ON TABLE audit.login_log TO auditor;


--
-- TOC entry 5418 (class 0 OID 0)
-- Dependencies: 248
-- Name: SEQUENCE login_log_log_id_seq; Type: ACL; Schema: audit; Owner: postgres
--

GRANT SELECT,USAGE ON SEQUENCE audit.login_log_log_id_seq TO auditor;


--
-- TOC entry 5419 (class 0 OID 0)
-- Dependencies: 259
-- Name: TABLE row_change_log; Type: ACL; Schema: audit; Owner: postgres
--

GRANT SELECT ON TABLE audit.row_change_log TO auditor;


--
-- TOC entry 5420 (class 0 OID 0)
-- Dependencies: 260
-- Name: TABLE row_change_log_archive; Type: ACL; Schema: audit; Owner: postgres
--

GRANT SELECT ON TABLE audit.row_change_log_archive TO auditor;


--
-- TOC entry 5421 (class 0 OID 0)
-- Dependencies: 262
-- Name: TABLE temp_access_log; Type: ACL; Schema: audit; Owner: postgres
--

GRANT SELECT ON TABLE audit.temp_access_log TO auditor;
GRANT SELECT,INSERT ON TABLE audit.temp_access_log TO zoo_jit_owner;


--
-- TOC entry 5422 (class 0 OID 0)
-- Dependencies: 261
-- Name: SEQUENCE temp_access_log_request_id_seq; Type: ACL; Schema: audit; Owner: postgres
--

GRANT USAGE ON SEQUENCE audit.temp_access_log_request_id_seq TO zoo_jit_owner;


--
-- TOC entry 5423 (class 0 OID 0)
-- Dependencies: 229
-- Name: TABLE enclosure_types; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT ON TABLE ref.enclosure_types TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE ref.enclosure_types TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE ref.enclosure_types TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.enclosure_types TO dml_admin;


--
-- TOC entry 5425 (class 0 OID 0)
-- Dependencies: 228
-- Name: SEQUENCE enclosure_types_type_id_seq; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE ref.enclosure_types_type_id_seq TO app_reader;
GRANT ALL ON SEQUENCE ref.enclosure_types_type_id_seq TO app_writer;
GRANT ALL ON SEQUENCE ref.enclosure_types_type_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE ref.enclosure_types_type_id_seq TO ddl_admin;


--
-- TOC entry 5426 (class 0 OID 0)
-- Dependencies: 227
-- Name: TABLE products; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT ON TABLE ref.products TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE ref.products TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE ref.products TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.products TO dml_admin;


--
-- TOC entry 5428 (class 0 OID 0)
-- Dependencies: 226
-- Name: SEQUENCE products_product_id_seq; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE ref.products_product_id_seq TO app_reader;
GRANT ALL ON SEQUENCE ref.products_product_id_seq TO app_writer;
GRANT ALL ON SEQUENCE ref.products_product_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE ref.products_product_id_seq TO ddl_admin;


--
-- TOC entry 5429 (class 0 OID 0)
-- Dependencies: 225
-- Name: TABLE species; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT ON TABLE ref.species TO app_reader;
GRANT SELECT,INSERT,UPDATE ON TABLE ref.species TO app_writer;
GRANT SELECT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE ref.species TO ddl_admin;
GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE ref.species TO dml_admin;


--
-- TOC entry 5431 (class 0 OID 0)
-- Dependencies: 224
-- Name: SEQUENCE species_species_id_seq; Type: ACL; Schema: ref; Owner: app_owner
--

GRANT SELECT,USAGE ON SEQUENCE ref.species_species_id_seq TO app_reader;
GRANT ALL ON SEQUENCE ref.species_species_id_seq TO app_writer;
GRANT ALL ON SEQUENCE ref.species_species_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE ref.species_species_id_seq TO ddl_admin;


--
-- TOC entry 5432 (class 0 OID 0)
-- Dependencies: 251
-- Name: TABLE ticket_webhooks; Type: ACL; Schema: stg; Owner: app_owner
--

GRANT SELECT,INSERT,DELETE,UPDATE ON TABLE stg.ticket_webhooks TO dml_admin;
GRANT SELECT,INSERT,UPDATE ON TABLE stg.ticket_webhooks TO app_writer;


--
-- TOC entry 5434 (class 0 OID 0)
-- Dependencies: 250
-- Name: SEQUENCE ticket_webhooks_webhook_id_seq; Type: ACL; Schema: stg; Owner: app_owner
--

GRANT ALL ON SEQUENCE stg.ticket_webhooks_webhook_id_seq TO dml_admin;
GRANT ALL ON SEQUENCE stg.ticket_webhooks_webhook_id_seq TO app_writer;


--
-- TOC entry 2171 (class 826 OID 33671)
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: app; Owner: app_owner
--

ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT SELECT,USAGE ON SEQUENCES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT ALL ON SEQUENCES TO app_writer;


--
-- TOC entry 2169 (class 826 OID 33669)
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: app; Owner: app_owner
--

ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT SELECT ON TABLES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA app GRANT SELECT,INSERT,UPDATE ON TABLES TO app_writer;


--
-- TOC entry 2172 (class 826 OID 33672)
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: ref; Owner: app_owner
--

ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA ref GRANT SELECT,USAGE ON SEQUENCES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA ref GRANT ALL ON SEQUENCES TO app_writer;


--
-- TOC entry 2170 (class 826 OID 33670)
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: ref; Owner: app_owner
--

ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA ref GRANT SELECT ON TABLES TO app_reader;
ALTER DEFAULT PRIVILEGES FOR ROLE app_owner IN SCHEMA ref GRANT SELECT,INSERT,UPDATE ON TABLES TO app_writer;


--
-- TOC entry 2174 (class 826 OID 33733)
-- Name: DEFAULT PRIVILEGES FOR SEQUENCES; Type: DEFAULT ACL; Schema: stg; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA stg GRANT ALL ON SEQUENCES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA stg GRANT ALL ON SEQUENCES TO dml_admin;


--
-- TOC entry 2173 (class 826 OID 33732)
-- Name: DEFAULT PRIVILEGES FOR TABLES; Type: DEFAULT ACL; Schema: stg; Owner: postgres
--

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA stg GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO app_writer;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA stg GRANT SELECT,INSERT,DELETE,UPDATE ON TABLES TO dml_admin;


--
-- TOC entry 4979 (class 3466 OID 33734)
-- Name: login_trigger; Type: EVENT TRIGGER; Schema: -; Owner: postgres
--

CREATE EVENT TRIGGER login_trigger ON login
   EXECUTE FUNCTION audit.log_connection();


ALTER EVENT TRIGGER login_trigger OWNER TO postgres;

-- Completed on 2026-12-11 14:01:03

--
-- PostgreSQL database dump complete
--

\unrestrict BaHyyg8R5uwfg0aifCRPAlNsQMdrigl69oe3sB1KAGZ4fTnYiA0QkWAncSauh0S

