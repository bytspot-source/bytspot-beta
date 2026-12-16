#!/usr/bin/env python3
"""Tests for iOS production signing asset validation helpers."""
import unittest

from validate_ios_signing_assets import associated_domains_allowed, missing_capabilities, missing_pass_types


class AssociatedDomainsAllowedTests(unittest.TestCase):
    def test_accepts_explicit_authorized_domain(self) -> None:
        self.assertTrue(
            associated_domains_allowed(
                {"applinks:bytspot.app"},
                {"applinks:bytspot.app"},
            )
        )

    def test_accepts_apple_wildcard_profile_authorization(self) -> None:
        self.assertTrue(associated_domains_allowed({"applinks:bytspot.app"}, {"*"}))

    def test_rejects_missing_or_unrelated_domain(self) -> None:
        self.assertFalse(associated_domains_allowed({"applinks:bytspot.app"}, set()))
        self.assertFalse(
            associated_domains_allowed(
                {"applinks:bytspot.app"},
                {"applinks:other.example"},
            )
        )


class MissingCapabilitiesTests(unittest.TestCase):
    KEY = "com.apple.developer.usernotifications.time-sensitive"

    def test_reports_capability_the_profile_predates(self) -> None:
        self.assertEqual(missing_capabilities({self.KEY: True}, {"aps-environment": "production"}), [self.KEY])

    def test_accepts_granted_capability_and_ignores_non_boolean_entitlements(self) -> None:
        self.assertEqual(missing_capabilities({self.KEY: True, "aps-environment": "production"}, {self.KEY: True}), [])


class MissingPassTypesTests(unittest.TestCase):
    KEY = "com.apple.developer.pass-type-identifiers"
    APP = {KEY: ["$(TeamIdentifierPrefix)pass.com.bytspot.app"]}

    def test_accepts_the_team_wildcard_a_wallet_profile_carries(self) -> None:
        self.assertEqual(missing_pass_types(self.APP, {self.KEY: ["TEAM123.*"]}, "TEAM123"), [])

    def test_accepts_the_exact_pass_type(self) -> None:
        self.assertEqual(missing_pass_types(self.APP, {self.KEY: ["TEAM123.pass.com.bytspot.app"]}, "TEAM123"), [])

    def test_rejects_a_profile_made_before_wallet(self) -> None:
        self.assertEqual(missing_pass_types(self.APP, {}, "TEAM123"), ["TEAM123.pass.com.bytspot.app"])

    def test_rejects_another_teams_wildcard(self) -> None:
        self.assertEqual(missing_pass_types(self.APP, {self.KEY: ["OTHER99.*"]}, "TEAM123"), ["TEAM123.pass.com.bytspot.app"])

    def test_nothing_required_when_the_app_reads_no_passes(self) -> None:
        self.assertEqual(missing_pass_types({}, {}, "TEAM123"), [])

if __name__ == "__main__":
    unittest.main()
