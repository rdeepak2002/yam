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
                precondition(!limited.ready && limited.next == missing)
                limited.requesting(missing)
                limited.check(all.subtracting([missing]))
                precondition(!limited.ready && limited.next == nil)
                limited.check(all)
                precondition(limited.ready == (missing != .screen))
            }
            plan.check(all)
            precondition(plan.ready)
            plan.check([])
            precondition(!plan.ready)
            for permission in plan.required {
                precondition(plan.next == permission)
                plan.requesting(permission)
                precondition(!plan.ready)
            }
            plan.check(all)
            precondition(plan.requiresRelaunch && !plan.ready)
        }
        print("Startup access policy passed")
    }
}
