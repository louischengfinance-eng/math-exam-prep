-- ============================================================================
-- MATHFLOW Supabase Database Migration
-- 完整資料庫 Schema：9 表 + Trigger + RLS + Views + RPC
-- 在 Supabase Dashboard → SQL Editor 中執行此檔案
-- ============================================================================

-- ─── 啟用必要擴充 ──────────────────────────────────────────────────────────────
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- ─── 表 1: profiles（擴展 auth.users）─────────────────────────────────────────
CREATE TABLE profiles (
  id UUID REFERENCES auth.users(id) ON DELETE CASCADE PRIMARY KEY,
  role TEXT NOT NULL DEFAULT 'student' CHECK (role IN ('student','parent','admin')),
  display_name TEXT NOT NULL,
  email TEXT NOT NULL,
  phone TEXT,
  avatar_url TEXT,
  grade SMALLINT,
  school TEXT,
  age SMALLINT,
  country TEXT DEFAULT 'TW',
  timezone TEXT DEFAULT 'Asia/Taipei',
  language TEXT DEFAULT 'zh-TW',
  status TEXT DEFAULT 'active' CHECK (status IN ('active','suspended','deleted')),
  registration_source TEXT,
  -- 商業化預留
  subscription_status TEXT DEFAULT 'free' CHECK (subscription_status IN ('free','trial','basic','premium')),
  trial_start_at TIMESTAMPTZ,
  trial_end_at TIMESTAMPTZ,
  plan_type TEXT,
  paid_at TIMESTAMPTZ,
  churn_risk_tag TEXT,
  acquisition_channel TEXT,
  utm_source TEXT,
  utm_medium TEXT,
  utm_campaign TEXT,
  referral_url TEXT,
  -- 統計
  total_usage_seconds INTEGER DEFAULT 0,
  total_login_count INTEGER DEFAULT 0,
  created_at TIMESTAMPTZ DEFAULT now(),
  updated_at TIMESTAMPTZ DEFAULT now(),
  last_login_at TIMESTAMPTZ
);

CREATE INDEX idx_profiles_role ON profiles(role);
CREATE INDEX idx_profiles_email ON profiles(email);
CREATE INDEX idx_profiles_status ON profiles(status);
CREATE INDEX idx_profiles_created_at ON profiles(created_at);

-- ─── 表 2: parent_student_bindings ────────────────────────────────────────────
CREATE TABLE parent_student_bindings (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  parent_id UUID REFERENCES profiles(id) ON DELETE CASCADE NOT NULL,
  student_id UUID REFERENCES profiles(id) ON DELETE CASCADE NOT NULL,
  bind_code TEXT UNIQUE,
  status TEXT DEFAULT 'active' CHECK (status IN ('pending','active','revoked')),
  created_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(parent_id, student_id)
);

CREATE INDEX idx_bindings_parent ON parent_student_bindings(parent_id);
CREATE INDEX idx_bindings_student ON parent_student_bindings(student_id);
CREATE INDEX idx_bindings_code ON parent_student_bindings(bind_code);

-- ─── 表 3: sessions（分析用 session）──────────────────────────────────────────
CREATE TABLE sessions (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE CASCADE,
  started_at TIMESTAMPTZ DEFAULT now(),
  ended_at TIMESTAMPTZ,
  duration_seconds INTEGER,
  device_info JSONB,
  ip_address INET
);

CREATE INDEX idx_sessions_user ON sessions(user_id);
CREATE INDEX idx_sessions_started ON sessions(started_at);

-- ─── 表 4: login_logs ────────────────────────────────────────────────────────
CREATE TABLE login_logs (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  event_type TEXT,
  provider TEXT,
  ip_address INET,
  user_agent TEXT,
  success BOOLEAN DEFAULT true,
  error_message TEXT,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_login_logs_user ON login_logs(user_id);
CREATE INDEX idx_login_logs_created ON login_logs(created_at);

-- ─── 表 5: page_views ────────────────────────────────────────────────────────
CREATE TABLE page_views (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  session_id UUID REFERENCES sessions(id),
  page_name TEXT,
  page_params JSONB,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_page_views_user ON page_views(user_id);
CREATE INDEX idx_page_views_session ON page_views(session_id);
CREATE INDEX idx_page_views_created ON page_views(created_at);

-- ─── 表 6: exam_events ───────────────────────────────────────────────────────
CREATE TABLE exam_events (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  session_id UUID REFERENCES sessions(id),
  exam_type TEXT,
  year TEXT,
  total_questions INTEGER,
  correct_count INTEGER,
  score_percent INTEGER,
  topic_breakdown JSONB,
  duration_seconds INTEGER,
  started_at TIMESTAMPTZ,
  completed_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_exam_events_user ON exam_events(user_id);
CREATE INDEX idx_exam_events_type ON exam_events(exam_type);
CREATE INDEX idx_exam_events_completed ON exam_events(completed_at);

-- ─── 表 7: user_events（泛用事件追蹤）────────────────────────────────────────
CREATE TABLE user_events (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE SET NULL,
  session_id UUID REFERENCES sessions(id),
  event_name TEXT NOT NULL,
  event_data JSONB,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_user_events_user ON user_events(user_id);
CREATE INDEX idx_user_events_name ON user_events(event_name);
CREATE INDEX idx_user_events_created ON user_events(created_at);

-- ─── 表 8: notebook_items（雲端同步錯題本）───────────────────────────────────
CREATE TABLE notebook_items (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE CASCADE NOT NULL,
  question_id TEXT,
  topic TEXT,
  question_html TEXT,
  options JSONB,
  correct_answer SMALLINT,
  user_answer SMALLINT,
  explain_data JSONB,
  mastered BOOLEAN DEFAULT false,
  created_at TIMESTAMPTZ DEFAULT now(),
  UNIQUE(user_id, question_id)
);

CREATE INDEX idx_notebook_user ON notebook_items(user_id);
CREATE INDEX idx_notebook_topic ON notebook_items(topic);

-- ─── 表 9: subscriptions（預留）──────────────────────────────────────────────
CREATE TABLE subscriptions (
  id UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id UUID REFERENCES profiles(id) ON DELETE CASCADE,
  plan_type TEXT,
  status TEXT DEFAULT 'free',
  started_at TIMESTAMPTZ,
  ended_at TIMESTAMPTZ,
  amount DECIMAL(10,2),
  currency TEXT DEFAULT 'TWD',
  payment_method TEXT,
  created_at TIMESTAMPTZ DEFAULT now()
);

CREATE INDEX idx_subscriptions_user ON subscriptions(user_id);

-- ─── Trigger：註冊時自動建立 profile ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION handle_new_user()
RETURNS TRIGGER AS $func$
BEGIN
  INSERT INTO public.profiles (id, email, display_name, role, registration_source)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(
      NEW.raw_user_meta_data->>'display_name',
      NEW.raw_user_meta_data->>'full_name',
      split_part(NEW.email, '@', 1)
    ),
    COALESCE(NEW.raw_user_meta_data->>'role', 'student'),
    COALESCE(NEW.raw_app_meta_data->>'provider', 'email')
  );
  RETURN NEW;
END;
$func$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION handle_new_user();

-- ─── Trigger：updated_at 自動更新 ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER AS $func$
BEGIN
  NEW.updated_at = now();
  RETURN NEW;
END;
$func$ LANGUAGE plpgsql;

CREATE TRIGGER profiles_updated_at
  BEFORE UPDATE ON profiles
  FOR EACH ROW EXECUTE FUNCTION update_updated_at();

-- ─── RLS 安全政策 ────────────────────────────────────────────────────────────
ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE parent_student_bindings ENABLE ROW LEVEL SECURITY;
ALTER TABLE sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE login_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE page_views ENABLE ROW LEVEL SECURITY;
ALTER TABLE exam_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE notebook_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE subscriptions ENABLE ROW LEVEL SECURITY;

-- 管理員判斷函數
CREATE OR REPLACE FUNCTION is_admin() RETURNS BOOLEAN AS $func$
  SELECT EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin');
$func$ LANGUAGE sql SECURITY DEFINER;

-- profiles
CREATE POLICY "read_own" ON profiles FOR SELECT USING (auth.uid() = id);
CREATE POLICY "update_own" ON profiles FOR UPDATE USING (auth.uid() = id);
CREATE POLICY "admin_read_all" ON profiles FOR SELECT USING (is_admin());
CREATE POLICY "admin_update_all" ON profiles FOR UPDATE USING (is_admin());
CREATE POLICY "parent_read_linked" ON profiles FOR SELECT USING (
  EXISTS (
    SELECT 1 FROM parent_student_bindings
    WHERE parent_id = auth.uid() AND student_id = profiles.id AND status = 'active'
  )
);

-- parent_student_bindings
CREATE POLICY "read_own_bindings" ON parent_student_bindings FOR SELECT
  USING (parent_id = auth.uid() OR student_id = auth.uid());
CREATE POLICY "insert_parent_binding" ON parent_student_bindings FOR INSERT
  WITH CHECK (parent_id = auth.uid());
CREATE POLICY "update_own_binding" ON parent_student_bindings FOR UPDATE
  USING (parent_id = auth.uid() OR student_id = auth.uid());
CREATE POLICY "admin_read_bindings" ON parent_student_bindings FOR SELECT
  USING (is_admin());

-- sessions
CREATE POLICY "insert_own_session" ON sessions FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "read_own_session" ON sessions FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "update_own_session" ON sessions FOR UPDATE USING (user_id = auth.uid());
CREATE POLICY "admin_read_sessions" ON sessions FOR SELECT USING (is_admin());

-- login_logs
CREATE POLICY "insert_login_logs" ON login_logs FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "admin_read_login_logs" ON login_logs FOR SELECT USING (is_admin());

-- page_views
CREATE POLICY "insert_page_views" ON page_views FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "admin_read_views" ON page_views FOR SELECT USING (is_admin());

-- exam_events
CREATE POLICY "insert_own_events" ON exam_events FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "read_own_exams" ON exam_events FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "admin_read_exams" ON exam_events FOR SELECT USING (is_admin());
-- 家長可看綁定學生的考試記錄
CREATE POLICY "parent_read_linked_exams" ON exam_events FOR SELECT USING (
  EXISTS (
    SELECT 1 FROM parent_student_bindings
    WHERE parent_id = auth.uid() AND student_id = exam_events.user_id AND status = 'active'
  )
);

-- user_events
CREATE POLICY "insert_user_events" ON user_events FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "admin_read_user_events" ON user_events FOR SELECT USING (is_admin());

-- notebook_items
CREATE POLICY "own_notebook" ON notebook_items FOR ALL USING (user_id = auth.uid());
CREATE POLICY "admin_read_notebook" ON notebook_items FOR SELECT USING (is_admin());

-- subscriptions
CREATE POLICY "read_own_subscription" ON subscriptions FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "admin_manage_subscriptions" ON subscriptions FOR ALL USING (is_admin());

-- ─── 分析用 Views ────────────────────────────────────────────────────────────
CREATE VIEW analytics_dau AS
SELECT date_trunc('day', started_at)::date AS day, COUNT(DISTINCT user_id) AS active_users
FROM sessions GROUP BY 1 ORDER BY 1 DESC;

CREATE VIEW analytics_wau AS
SELECT date_trunc('week', started_at)::date AS week, COUNT(DISTINCT user_id) AS active_users
FROM sessions GROUP BY 1 ORDER BY 1 DESC;

CREATE VIEW analytics_mau AS
SELECT date_trunc('month', started_at)::date AS month, COUNT(DISTINCT user_id) AS active_users
FROM sessions GROUP BY 1 ORDER BY 1 DESC;

CREATE VIEW analytics_reg_sources AS
SELECT registration_source, role, COUNT(*) AS cnt, date_trunc('day', created_at)::date AS day
FROM profiles GROUP BY 1, 2, 4 ORDER BY 4 DESC;

-- ─── RPC：生成家長-學生綁定碼 ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION generate_bind_code()
RETURNS TEXT AS $func$
DECLARE
  code TEXT;
  cnt INTEGER;
BEGIN
  LOOP
    code := upper(substr(md5(random()::text), 1, 6));
    SELECT count(*) INTO cnt FROM parent_student_bindings WHERE bind_code = code;
    IF cnt = 0 THEN
      RETURN code;
    END IF;
  END LOOP;
END;
$func$ LANGUAGE plpgsql;

-- RPC：家長生成綁定碼
CREATE OR REPLACE FUNCTION create_bind_code()
RETURNS JSON AS $func$
DECLARE
  caller_role TEXT;
  code TEXT;
  result JSON;
BEGIN
  SELECT role INTO caller_role FROM profiles WHERE id = auth.uid();
  IF caller_role != 'parent' THEN
    RETURN json_build_object('error', '只有家長可以生成綁定碼');
  END IF;

  code := generate_bind_code();

  INSERT INTO parent_student_bindings (parent_id, student_id, bind_code, status)
  VALUES (auth.uid(), auth.uid(), code, 'pending');

  RETURN json_build_object('code', code);
END;
$func$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC：學生使用綁定碼
CREATE OR REPLACE FUNCTION redeem_bind_code(input_code TEXT)
RETURNS JSON AS $func$
DECLARE
  caller_role TEXT;
  binding RECORD;
BEGIN
  SELECT role INTO caller_role FROM profiles WHERE id = auth.uid();
  IF caller_role != 'student' THEN
    RETURN json_build_object('error', '只有學生可以使用綁定碼');
  END IF;

  SELECT * INTO binding FROM parent_student_bindings
  WHERE bind_code = upper(input_code) AND status = 'pending';

  IF NOT FOUND THEN
    RETURN json_build_object('error', '綁定碼無效或已使用');
  END IF;

  UPDATE parent_student_bindings
  SET student_id = auth.uid(), status = 'active'
  WHERE id = binding.id;

  RETURN json_build_object('success', true, 'parent_id', binding.parent_id);
END;
$func$ LANGUAGE plpgsql SECURITY DEFINER;

-- RPC：記錄登入事件
CREATE OR REPLACE FUNCTION log_login_event(
  p_event_type TEXT,
  p_provider TEXT,
  p_user_agent TEXT DEFAULT NULL,
  p_success BOOLEAN DEFAULT true,
  p_error_message TEXT DEFAULT NULL
)
RETURNS VOID AS $func$
BEGIN
  INSERT INTO login_logs (user_id, event_type, provider, user_agent, success, error_message)
  VALUES (auth.uid(), p_event_type, p_provider, p_user_agent, p_success, p_error_message);

  IF p_event_type = 'login' AND p_success THEN
    UPDATE profiles
    SET last_login_at = now(), total_login_count = total_login_count + 1
    WHERE id = auth.uid();
  END IF;
END;
$func$ LANGUAGE plpgsql SECURITY DEFINER;

-- ─── 首位管理員設定（取消註解並替換 email 後執行）─────────────────────────────
-- UPDATE profiles SET role = 'admin' WHERE email = 'louis.cheng.finance@icloud.com';
