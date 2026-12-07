#include "single_instance.h"

#include <cstdint>
#include <limits>

namespace {

// "Local\" scopes the mutex to the interactive session. App data lives in
// the per-user %APPDATA%, but activation can only target a window in the
// same session anyway; cross-user single instance is neither possible (no
// window to message) nor desirable on a multi-user machine.
std::wstring g_mutex_name = L"Local\\FaixaLivre-SingleInstance";
std::wstring g_message_name = L"FaixaLivre-ActivateInstance";
std::wstring g_property_name = L"FaixaLivre-InstanceWindow";

// Time to wait for the primary instance's window to appear and answer. The
// window only pumps messages once Flutter startup finishes, which can take
// several seconds on a cold machine.
constexpr unsigned kActivationTimeoutMs = 10000;
constexpr unsigned kActivationPollMs = 100;
constexpr DWORD kHandshakeTimeoutMs = 2000;

UINT g_activation_message = 0;

BOOL CALLBACK FindInstanceWindow(HWND hwnd, LPARAM lparam) {
  if (::GetPropW(hwnd, g_property_name.c_str()) != nullptr) {
    *reinterpret_cast<HWND*>(lparam) = hwnd;
    return FALSE;
  }
  return TRUE;
}

HWND InstanceWindow() {
  HWND result = nullptr;
  ::EnumWindows(FindInstanceWindow, reinterpret_cast<LPARAM>(&result));
  return result;
}

// One lock-check + activation round for ypm_single_instance::ResolveStartupRole.
class Win32Probe {
 public:
  explicit Win32Probe(HANDLE mutex) : mutex_(mutex), start_(::GetTickCount64()) {}

  ypm_single_instance::ProbeResult Attempt() {
    // If the primary instance died before creating (or finishing) its
    // window, the mutex is acquirable: continue as the new primary instead
    // of exiting. WAIT_ABANDONED also means we now own it.
    const DWORD wait = ::WaitForSingleObject(mutex_, 0);
    if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) {
      return ypm_single_instance::ProbeResult::kLockAcquired;
    }

    const HWND hwnd = InstanceWindow();
    if (hwnd == nullptr) {
      return ypm_single_instance::ProbeResult::kNotYet;
    }

    // The second instance was launched by the user and usually holds
    // foreground rights; the hidden primary never does. Hand the rights
    // over before asking it to call SetForegroundWindow on itself.
    DWORD owner_pid = 0;
    ::GetWindowThreadProcessId(hwnd, &owner_pid);
    if (owner_pid != 0) {
      ::AllowSetForegroundWindow(owner_pid);
    }

    DWORD_PTR response = 0;
    const LRESULT sent = ::SendMessageTimeoutW(
        hwnd, ypm_single_instance::ActivationMessage(),
        static_cast<WPARAM>(ypm_single_instance::kActivationToken), 0,
        SMTO_ABORTIFHUNG, kHandshakeTimeoutMs, &response);
    if (sent != 0 &&
        response ==
            static_cast<DWORD_PTR>(ypm_single_instance::kActivationToken)) {
      return ypm_single_instance::ProbeResult::kActivated;
    }
    return ypm_single_instance::ProbeResult::kNotYet;
  }

  unsigned ElapsedMs() const {
    const ULONGLONG elapsed = ::GetTickCount64() - start_;
    return elapsed > std::numeric_limits<unsigned>::max()
           ? std::numeric_limits<unsigned>::max()
           : static_cast<unsigned>(elapsed);
  }

  void Sleep(unsigned ms) { ::Sleep(ms); }

 private:
  HANDLE mutex_;
  ULONGLONG start_;
};

}  // namespace

namespace ypm_single_instance {

void SetPortableDirectory(const std::wstring& directory) {
  auto normalized = directory;
  ::CharLowerBuffW(normalized.data(), static_cast<DWORD>(normalized.size()));
  std::uint64_t hash = 14695981039346656037ull;
  for (const auto character : normalized) {
    hash ^= character;
    hash *= 1099511628211ull;
  }
  const auto prefix = L"FaixaLivre-Portable-" + std::to_wstring(hash);
  g_mutex_name = L"Local\\" + prefix + L"-SingleInstance";
  g_message_name = prefix + L"-ActivateInstance";
  g_property_name = prefix + L"-InstanceWindow";
}

UINT ActivationMessage() {
  if (g_activation_message == 0) {
    g_activation_message = ::RegisterWindowMessageW(g_message_name.c_str());
  }
  return g_activation_message;
}

void MarkAsInstanceWindow(HWND hwnd) {
  ::SetPropW(hwnd, g_property_name.c_str(),
             reinterpret_cast<HANDLE>(static_cast<UINT_PTR>(1)));
}

void UnmarkInstanceWindow(HWND hwnd) {
  ::RemovePropW(hwnd, g_property_name.c_str());
}

StartupDecision ResolveStartup() {
  StartupDecision decision{StartupRole::kPrimary, nullptr};

  // Without a mutex there is no safe way to detect a running instance.
  // Starting up is the lesser evil: a failure here means the object
  // namespace itself is broken, in which case the app could barely run
  // anyway, and exiting would make YesPlayMusic unusable for everyone hit
  // by it. Documented as a deliberate fail-open.
  const HANDLE mutex =
      ::CreateMutexW(nullptr, TRUE, g_mutex_name.c_str());
  if (mutex == nullptr) {
    return decision;
  }

  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    // Another instance owns the lock. Handshake with its window; the loop
    // covers the startup race where the mutex exists but the primary's
    // window (or its message pump) is not up yet.
    Win32Probe probe(mutex);
    decision.role =
        ResolveStartupRole(&probe, kActivationTimeoutMs, kActivationPollMs);
    if (decision.role == StartupRole::kPrimary) {
      // The previous owner exited; the probe acquired the mutex for this
      // thread, which keeps it owned for the process lifetime.
      decision.lock = mutex;
    } else {
      ::CloseHandle(mutex);
    }
    return decision;
  }

  decision.lock = mutex;
  return decision;
}

void CloseStartupLock(HANDLE lock) {
  if (lock != nullptr) {
    ::ReleaseMutex(lock);
    ::CloseHandle(lock);
  }
}

}  // namespace ypm_single_instance
