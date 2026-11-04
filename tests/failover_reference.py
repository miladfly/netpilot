"""Pure, offline NetPilot failover policy reference (NOT router integration).

This reference function never changes routes, firewalls, DNS, VPNs, or network state.
In production, a privileged controller must own atomic policy updates and prove
that all non-Iranian traffic remains fail-closed throughout transitions.
"""
from dataclasses import dataclass, field
from typing import Mapping


@dataclass
class FailoverPolicy:
    profiles: tuple[str, ...] = ("wireguard", "openvpn", "vless", "amneziawg")
    consecutive_failures: int = 3
    return_stable_seconds: float = 300.0
    active: str | None = "wireguard"
    failure_count: int = 0
    primary_healthy_since: float | None = None
    history: list[str] = field(default_factory=list)

    def __post_init__(self) -> None:
        if not self.profiles or len(set(self.profiles)) != len(self.profiles):
            raise ValueError("profiles must be unique and nonempty")
        if not 1 <= self.consecutive_failures <= 20:
            raise ValueError("consecutive_failures out of range")
        if self.return_stable_seconds < 0:
            raise ValueError("return_stable_seconds must be nonnegative")
        if self.active is not None and self.active not in self.profiles:
            raise ValueError("active is not a known profile")

    def observe(self, checks: Mapping[str, bool], now_seconds: float) -> dict[str, object]:
        """Observe already-verified tunnel health; return intent, never apply routes.

        Missing checks are treated as unhealthy to fail closed. All probes must
        be bound to their respective tunnels and test a real HTTPS destination.
        """
        primary = self.profiles[0]
        primary_ok = checks.get(primary, False) is True
        if primary_ok:
            if self.primary_healthy_since is None:
                self.primary_healthy_since = now_seconds
        else:
            self.primary_healthy_since = None

        if self.active is None:
            healthy = next((p for p in self.profiles if checks.get(p, False) is True), None)
            if healthy is not None:
                self.active = healthy
                self.failure_count = 0
                self.history.append(f"{now_seconds}: recovered via {healthy}")
            return self._snapshot()

        current_ok = checks.get(self.active, False) is True
        if current_ok:
            self.failure_count = 0
        else:
            self.failure_count += 1
            if self.failure_count >= self.consecutive_failures:
                next_healthy = next((p for p in self.profiles if p != self.active and checks.get(p, False) is True), None)
                prev = self.active
                self.active = next_healthy
                self.failure_count = 0
                self.history.append(f"{now_seconds}: {prev} unhealthy => {self.active or 'BLOCKED'}")

        if (
            self.active not in (None, primary)
            and primary_ok
            and self.primary_healthy_since is not None
            and now_seconds - self.primary_healthy_since >= self.return_stable_seconds
        ):
            prev = self.active
            self.active = primary
            self.failure_count = 0
            self.history.append(f"{now_seconds}: stable primary restored from {prev}")
        return self._snapshot()

    def _snapshot(self) -> dict[str, object]:
        return {
            "foreign_route": self.active if self.active else "BLOCKED",
            "iran_route": "DIRECT_WAN",
            "fail_closed": self.active is None,
            "active_profile": self.active,
            "failure_count": self.failure_count,
        }
