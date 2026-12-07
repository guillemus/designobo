use ../lib.nu *

start
let page = project Fz
let project_id = sql "SELECT id FROM projects WHERE name = ?" Fz | into string
cli rules add $project_id "Components go on the Components page."
open-project Fz
steps click:@tab:Rules wait:300 "click:@field:Project rules" wait:300
cli rules add $project_id "Empty states go last in each row."
steps type:User wait:300 key:escape wait:300 idle
let rules = sql "SELECT rules FROM projects WHERE id = ?" ($project_id | into int)
expect $rules "Components go on the Components page." "typing in the open rules dialog dropped the rule that was there"
expect $rules "Empty states go last in each row." "typing in the open rules dialog dropped the rule the agent added"
expect $rules "User" "the typed text wasn't saved"
