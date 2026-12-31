"""Which build an app is, and the cutoff below which the server stops answering it
(clients.py, clients.json; specs/current/logic/app-builds.md)."""

import json

import pytest

import clients


def ios(build, version="1.1"):
    return {"X-Ceol-Client": f"ios/{version} (build {build})"}


@pytest.fixture
def table(tmp_path, monkeypatch):
    """clients.json for one test: `table(ios={"latest": 9, "min": 7})`."""
    file = tmp_path / "clients.json"
    monkeypatch.setattr(clients, "FILE", file)
    monkeypatch.setattr(clients, "_loaded", None)

    def write(**platforms):
        rows = {
            "ios": {"latest": 0, "min": 0, "url": "https://example.test/ios"},
            "android": {"latest": 0, "min": 0, "url": "https://example.test/android"},
        }
        for name, row in platforms.items():
            rows[name].update(row)
        file.write_text(json.dumps(rows))
        monkeypatch.setattr(clients, "_loaded", None)
        return file

    write()
    return write


class TestNamed:
    def test_the_header_the_apps_send(self):
        assert clients.named("ios/1.1 (build 66)") == ("ios", 66)
        assert clients.named("android/1.1 (build 3)") == ("android", 3)

    @pytest.mark.parametrize(
        "header",
        [
            None,
            "",
            "ios/1.1",
            "ios/1.1 (build dev)",
            "web/abc123 (build 4)",
            "macos/lab-drafts",
            "ios/0.0.0 (contract-test)",
        ],
    )
    def test_no_app_or_no_build_number(self, header):
        assert clients.named(header) is None


class TestTheFile:
    def test_the_real_file_names_both_platforms(self):
        for platform in clients.PLATFORMS:
            told = clients.release(platform)
            assert set(told) == {"latest", "min", "url"}
            assert told["min"] <= told["latest"] or told["latest"] == 0
            assert told["url"].startswith("https://")
        assert clients.release("web") is None

    def test_set_latest_never_lowers(self, table):
        file = table(ios={"latest": 9})
        clients.set_latest("ios", 12, file)
        clients.set_latest("ios", 10, file)
        assert json.loads(file.read_text())["ios"]["latest"] == 12
        assert json.loads(file.read_text())["android"]["latest"] == 0

    def test_a_changed_file_is_read_again(self, table):
        table(ios={"min": 3})
        assert clients.release("ios")["min"] == 3
        table(ios={"min": 8})
        assert clients.release("ios")["min"] == 8


class TestAppConfig:
    def test_tells_an_app_about_its_platform(self, client, table):
        table(ios={"latest": 9, "min": 7}, android={"latest": 4})
        body = client.get("/api/app-config", headers=ios(8)).get_json()
        assert body["app"] == {"latest": 9, "min": 7, "url": "https://example.test/ios"}
        assert body["force_upgrade"] is False
        body = client.get(
            "/api/app-config", headers={"X-Ceol-Client": "android/1.1 (build 4)"}
        ).get_json()
        assert body["app"]["latest"] == 4

    def test_the_web_is_told_nothing(self, client, table):
        table(ios={"latest": 9, "min": 7})
        assert client.get("/api/app-config").get_json()["app"] is None

    def test_below_the_cutoff_it_still_answers_and_says_force_upgrade(
        self, client, table
    ):
        # The builds from before `app` act on force_upgrade alone.
        table(ios={"latest": 9, "min": 7})
        r = client.get("/api/app-config", headers=ios(6))
        assert r.status_code == 200
        assert r.get_json()["force_upgrade"] is True
        assert r.get_json()["app"]["min"] == 7


class TestTheCutoff:
    def test_everything_else_is_426(self, client, table):
        table(ios={"latest": 9, "min": 7})
        for method, path in [
            ("GET", "/api/me"),
            ("GET", "/api/sessions"),
            ("POST", "/api/auth/login"),
            ("GET", "/api/no-such-thing"),
        ]:
            r = client.open(
                path,
                method=method,
                headers=ios(6),
                json={} if method == "POST" else None,
            )
            assert r.status_code == 426, path
            body = r.get_json()
            assert body["success"] is False
            assert body["code"] == "upgrade_required"
            assert body["message"] == body["error"] and "too old" in body["message"]
            assert body["app"] == {
                "latest": 9,
                "min": 7,
                "url": "https://example.test/ios",
            }

    def test_the_refusal_is_in_the_apps_language(self, client, table):
        table(ios={"min": 7})
        r = client.get("/api/me", headers={**ios(6), "Accept-Language": "ga"})
        assert r.status_code == 426
        assert "too old" not in r.get_json()["message"]

    def test_the_cutoff_itself_and_above_are_let_in(self, client, table):
        table(ios={"latest": 9, "min": 7})
        assert client.get("/api/sessions", headers=ios(7)).status_code != 426
        assert client.get("/api/sessions", headers=ios(9)).status_code != 426

    def test_one_platforms_cutoff_is_not_the_others(self, client, table):
        table(ios={"min": 7})
        assert (
            client.get(
                "/api/sessions", headers={"X-Ceol-Client": "android/1.1 (build 1)"}
            ).status_code
            != 426
        )

    @pytest.mark.parametrize(
        "header", [None, "ios/1.1 (build dev)", "ios/1.1", "web/abc (build 1)"]
    )
    def test_the_web_scripts_and_development_builds_are_never_refused(
        self, client, table, header
    ):
        table(ios={"min": 7}, android={"min": 7})
        headers = {"X-Ceol-Client": header} if header else {}
        assert client.get("/api/sessions", headers=headers).status_code != 426

    def test_pages_are_not_refused(self, client, table):
        table(ios={"min": 7})
        assert client.get("/help", headers=ios(6)).status_code != 426
