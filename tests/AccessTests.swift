import Foundation

@main
enum AccessTests {
    static func main() {
        for installed in [false, true] {
            var plan = AccessPlan(chromeInstalled: installed)
            precondition(!plan.ready)
            let all = Set(plan.required)
            precondition(all.contains(.chrome) == installed)
            for missing in all {
                var limited = AccessPlan(chromeInstalled: installed)
                limited.check(all.subtracting([missing]))
                precondition(!limited.ready)
                limited.requesting(missing)
                limited.check(all.subtracting([missing]))
                precondition(!limited.ready)
                limited.check(all)
                precondition(limited.ready == (missing != .screen))
            }
            plan.check(all)
            precondition(plan.ready)
            plan.check([])
            precondition(!plan.ready)
            for permission in plan.required {
                plan.requesting(permission)
                precondition(!plan.ready)
            }
            plan.check(all)
            precondition(plan.requiresRelaunch && !plan.ready)
        }
        for declined: Permission in [.screen, .accessibility, .chrome] {
            var choice = AccessPlan(chromeInstalled: true, disabled: [declined])
            precondition(!choice.required.contains(declined))
            precondition(choice.required.isEmpty == (declined != .chrome))
            choice.check(Set(choice.required))
            precondition(choice.ready && !choice.requiresRelaunch)
        }
        precondition(SystemCheck(version: "26.5.2", previous: nil).ready)
        var check = SystemCheck(version: "26.6.0", previous: "26.5.2")
        precondition(!check.ready)
        check.accept(remember: false)
        precondition(check.ready)
        precondition(!SystemCheck(version: "26.6.0", previous: nil).ready)
        precondition(SystemCheck(version: "26.6.0", previous: "26.6.0").ready)
        precondition(!SystemCheck(version: "26.6.1", previous: "26.6.0").ready)
        print("Startup access and macOS version checks passed")
    }
}
