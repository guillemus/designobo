package designobo

@(require) import "app:config"
import "app:db"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

LICENSE_SANDBOX :: #config(LICENSE_SANDBOX, false)

when LICENSE_SANDBOX {
	POLAR_API :: "https://sandbox-api.polar.sh"
	POLAR_ORG_ID :: "952c255e-55ab-43ee-9a99-05797792498e"
	BUY_URL :: "https://sandbox-api.polar.sh/v1/checkout-links/polar_cl_gLRu9JVsM2FMU2DgLgkO8Ve5tVpwlPIpFoLZF38goJr/redirect"
	MANAGE_URL :: "https://sandbox.polar.sh/bytebridge-dev/portal"
} else {
	POLAR_API :: "https://api.polar.sh"
	POLAR_ORG_ID :: "57207038-dcbd-4632-a8f5-4476b789488d"
	BUY_URL :: "https://designobo.com/buy"
	MANAGE_URL :: "https://designobo.com/account"
}

LICENSE_OFFLINE_DAYS :: 14
LICENSE_CHECK_HOURS :: 24
LICENSE_TRIAL_DAYS :: 30

@(private = "file")
SECONDS_PER_DAY :: 86400

License_Status :: enum {
	Personal,
	Active,
	Offline,
	Ended,
}

License :: struct {
	key:        string,
	activation: string,
	name:       string,
	email:      string,
	machine:    string,
	checked:    i64,
	ended:      bool,
}

License_Result :: enum {
	Ok,
	No_Network,
	Not_Found,
	Too_Many_Macs,
	Busy,
	Failed,
}

@(private = "file")
Polar_Customer :: struct {
	email: string,
	name:  string,
}

@(private = "file")
Polar_Key :: struct {
	status:   string,
	customer: Polar_Customer,
}

@(private = "file")
Polar_Activation :: struct {
	id:          string,
	license_key: Polar_Key,
}

@(private = "file")
Polar_Validated :: struct {
	status:   string,
	customer: Polar_Customer,
}

license_load :: proc(allocator := context.allocator) -> (license: License, err: db.Error) {
	checked_pref := db.pref_get("license_checked", context.temp_allocator) or_return
	checked, _ := strconv.parse_i64(checked_pref)
	ended_pref := db.pref_get("license_ended", context.temp_allocator) or_return

	license.key = db.pref_get("license_key", allocator) or_return
	license.activation = db.pref_get("license_activation", allocator) or_return
	license.name = db.pref_get("license_name", allocator) or_return
	license.email = db.pref_get("license_email", allocator) or_return
	license.machine = db.pref_get("license_machine", allocator) or_return
	license.checked = checked
	license.ended = ended_pref == "1"
	return license, nil
}

license_save :: proc(license: License) -> (err: db.Error) {
	db.begin() or_return
	defer if err != nil do db.rollback()

	db.pref_set("license_key", license.key) or_return
	db.pref_set("license_activation", license.activation) or_return
	db.pref_set("license_name", license.name) or_return
	db.pref_set("license_email", license.email) or_return
	db.pref_set("license_machine", license.machine) or_return
	db.pref_set("license_checked", fmt.tprint(license.checked)) or_return

	ended := ""
	if license.ended do ended = "1"

	db.pref_set("license_ended", ended) or_return
	return db.commit()
}

license_status :: proc(license: License) -> License_Status {
	if license.key == "" do return .Personal

	if license.ended do return .Ended

	if unix_now() - license.checked > LICENSE_OFFLINE_DAYS * SECONDS_PER_DAY {
		return .Offline
	}

	return .Active
}

license_due :: proc(license: License) -> bool {
	return(
		license.key != "" &&
		!license.ended &&
		unix_now() - license.checked > LICENSE_CHECK_HOURS * 3600 \
	)
}

trial_start :: proc() -> (err: db.Error) {
	db.begin() or_return
	defer if err != nil do db.rollback()
	first_seen_pref := db.pref_get("first_seen", context.temp_allocator) or_return
	if _, ok := strconv.parse_i64(first_seen_pref); !ok {
		db.pref_set("first_seen", fmt.tprint(unix_now())) or_return
	}
	return db.commit()
}

trial_days_left :: proc() -> (days: int, err: db.Error) {
	first_seen_pref := db.pref_get("first_seen", context.temp_allocator) or_return
	first, ok := strconv.parse_i64(first_seen_pref)
	if !ok do first = unix_now()

	used := int((unix_now() - first) / SECONDS_PER_DAY)
	return max(LICENSE_TRIAL_DAYS - used, 0), nil
}

unix_now :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

machine_name :: proc(allocator := context.allocator) -> string {
	names: posix.utsname
	if posix.uname(&names) != 0 do return strings.clone("This Mac", allocator)

	name := strings.trim_suffix(string(cstring(&names.nodename[0])), ".local")
	name, _ = strings.replace_all(name, "-", " ", context.temp_allocator)
	if name == "" do return strings.clone("This Mac", allocator)

	return strings.clone(name, allocator)
}

license_activate :: proc(
	key: string,
	allocator := context.allocator,
) -> (
	License,
	License_Result,
) {
	key := strings.trim_space(key)
	machine := machine_name(allocator)
	body := fmt.tprintf(
		`{{"key":%q,"organization_id":%q,"label":%q,"conditions":{{}},"meta":{{}}}}`,
		key,
		POLAR_ORG_ID,
		machine,
	)

	status, response, ok := polar_post("activate", body)
	if !ok do return {}, .No_Network

	switch status {
	case 200, 201:
	case 403:
		return {}, .Too_Many_Macs
	case 404, 422:
		return {}, .Not_Found
	case 429:
		return {}, .Busy
	case:
		return {}, .Failed
	}

	activation: Polar_Activation
	unmarshal_err := json.unmarshal(response, &activation, allocator = context.temp_allocator)
	if unmarshal_err != nil || activation.id == "" {
		return {}, .Failed
	}

	key_status := activation.license_key.status
	if key_status != "" && key_status != "granted" {
		return {}, .Not_Found
	}

	return License {
			key = strings.clone(key, allocator),
			activation = strings.clone(activation.id, allocator),
			name = strings.clone(activation.license_key.customer.name, allocator),
			email = strings.clone(activation.license_key.customer.email, allocator),
			machine = machine,
			checked = unix_now(),
		},
		.Ok
}

license_validate :: proc(license: ^License, allocator := context.allocator) -> License_Result {
	body := fmt.tprintf(
		`{{"key":%q,"organization_id":%q,"activation_id":%q}}`,
		license.key,
		POLAR_ORG_ID,
		license.activation,
	)

	status, response, ok := polar_post("validate", body)
	if !ok do return .No_Network

	switch status {
	case 200:
	case 404, 422:
		license.ended = true
		return .Not_Found
	case:
		return .Failed
	}

	validated: Polar_Validated
	if json.unmarshal(response, &validated, allocator = context.temp_allocator) != nil {
		return .Failed
	}

	license.ended = validated.status != "granted"
	license.checked = unix_now()
	if validated.customer.name != "" {
		license.name = strings.clone(validated.customer.name, allocator)
	}
	if validated.customer.email != "" {
		license.email = strings.clone(validated.customer.email, allocator)
	}

	if license.ended do return .Not_Found

	return .Ok
}

license_deactivate :: proc(license: License) -> License_Result {
	body := fmt.tprintf(
		`{{"key":%q,"organization_id":%q,"activation_id":%q}}`,
		license.key,
		POLAR_ORG_ID,
		license.activation,
	)

	status, _, ok := polar_post("deactivate", body)
	if !ok do return .No_Network

	switch status {
	case 200, 204, 404:
		return .Ok
	}

	return .Failed
}

license_result_text :: proc(result: License_Result) -> string {
	switch result {
	case .Ok:
		return ""
	case .No_Network:
		return "Couldn't reach Polar. Check your connection and try again."
	case .Not_Found:
		return "That key isn't valid. Check it in your Polar account and try again."
	case .Too_Many_Macs:
		return "This key is already on 3 Macs. Remove one in Manage subscription, then try again."
	case .Busy:
		return "Polar is busy. Try again in a minute."
	case .Failed:
		return "Polar couldn't activate the key. Try again in a minute."
	}

	return ""
}

cli_license :: proc(raw: []string) -> int {
	if err := cli_open(); err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}
	defer db.close()

	license, read_err := license_load()
	if read_err != nil {
		fmt.eprintln("designobo:", cli_db_error(read_err))
		return 1
	}
	arg := ""
	if len(raw) > 0 do arg = raw[0]

	switch arg {
	case "":
		return cli_license_print(license)

	case "check":
		if license.key == "" {
			fmt.println("No license on this Mac.")
			return 0
		}

		result := license_validate(&license)
		if err := license_save(license); err != nil {
			fmt.eprintln("designobo:", cli_db_error(err))
			return 1
		}
		notify_post()
		if result == .No_Network || result == .Busy || result == .Failed {
			fmt.eprintln("designobo:", license_result_text(result))
			return 1
		}

		return cli_license_print(license)

	case "remove":
		if license.key == "" {
			fmt.println("No license on this Mac.")
			return 0
		}

		if result := license_deactivate(license); result != .Ok {
			fmt.eprintln("designobo:", license_result_text(result))
			return 1
		}

		if err := license_save({}); err != nil {
			fmt.eprintln("designobo:", cli_db_error(err))
			return 1
		}
		notify_post()
		fmt.println("Removed the license from this Mac.")
		return 0
	}

	activated, result := license_activate(arg)
	if result != .Ok {
		fmt.eprintln("designobo:", license_result_text(result))
		return 1
	}

	if license.key != "" && license.activation != activated.activation {
		license_deactivate(license)
	}

	if err := license_save(activated); err != nil {
		fmt.eprintln("designobo:", cli_db_error(err))
		return 1
	}
	notify_post()
	return cli_license_print(activated)
}

cli_license_print :: proc(license: License) -> int {
	switch license_status(license) {
	case .Personal:
		days, err := trial_days_left()
		if err != nil {
			fmt.eprintln("designobo:", cli_db_error(err))
			return 1
		}
		if days > 0 {
			fmt.printfln(
				"Personal use. Commercial trial: %d days left. Buy a license at %s",
				days,
				BUY_URL,
			)
		} else {
			fmt.printfln(
				"Personal use. Commercial trial ended. Using it for work? Buy a license at %s",
				BUY_URL,
			)
		}
		return 0
	case .Active:
		fmt.println("Active")
	case .Offline:
		fmt.printfln(
			"Not checked for %d days: connect to the internet to check it again",
			LICENSE_OFFLINE_DAYS,
		)
	case .Ended:
		fmt.printfln("Ended: the subscription isn't active. Manage it at %s", MANAGE_URL)
	}

	who := license.name
	if who == "" do who = license.email
	if who != "" do fmt.println("Licensed to", who)
	fmt.println("This Mac:", license.machine)
	fmt.println("Key:", license_masked(license.key))
	return 0
}

license_masked :: proc(key: string) -> string {
	if len(key) <= 6 do return key

	return fmt.tprintf("****-%s", key[len(key) - 6:])
}

@(private = "file")
polar_post :: proc(action, body: string) -> (status: int, response: []u8, ok: bool) {
	when LICENSE_SANDBOX || DUI_TEST {
		if scenario := config.env.fake_polar; scenario != "" {
			return polar_fake(scenario, action)
		}
	}

	return http_post_json(
		fmt.tprintf("%s/v1/customer-portal/license-keys/%s", POLAR_API, action),
		body,
		context.temp_allocator,
	)
}

when LICENSE_SANDBOX || DUI_TEST {
	@(private = "file")
	FAKE_CUSTOMER :: `{"id":"c2e5ff8d-63a3-4af5-9fec-db674ff2b110","email":"jane@example.com","name":"Jane Doe"}`

	@(private = "file")
	FAKE_KEY ::
		`{"id":"76b25bd7-e325-43f6-bafc-1124a302e443","organization_id":"952c255e-55ab-43ee-9a99-05797792498e","customer_id":"c2e5ff8d-63a3-4af5-9fec-db674ff2b110","customer":` +
		FAKE_CUSTOMER +
		`,"benefit_id":"403965b8-f481-4d55-b021-b01fc1a1ee3c","key":"DESIGNOBO-FAKE","display_key":"****-F52A0C","status":"granted","limit_activations":3,"usage":0,"limit_usage":null,"validations":4,"last_validated_at":"2026-11-22T20:00:00Z","expires_at":null}`

	@(private = "file")
	FAKE_ACTIVATION ::
		`{"id":"5f0b4a3e-9a7c-4f5e-8f3a-2d7a1c9b6e10","license_key_id":"76b25bd7-e325-43f6-bafc-1124a302e443","label":"This Mac","meta":{},"created_at":"2026-11-22T20:00:00Z","modified_at":null,"license_key":` +
		FAKE_KEY +
		`}`

	@(private = "file")
	FAKE_VALIDATED ::
		`{"id":"76b25bd7-e325-43f6-bafc-1124a302e443","organization_id":"952c255e-55ab-43ee-9a99-05797792498e","customer_id":"c2e5ff8d-63a3-4af5-9fec-db674ff2b110","customer":` +
		FAKE_CUSTOMER +
		`,"benefit_id":"403965b8-f481-4d55-b021-b01fc1a1ee3c","key":"DESIGNOBO-FAKE","display_key":"****-F52A0C","status":"granted","limit_activations":3,"usage":0,"limit_usage":null,"validations":5,"last_validated_at":"2026-11-22T20:00:00Z","expires_at":null,"activation":null}`

	@(private = "file")
	FAKE_NOT_FOUND :: `{"error":"ResourceNotFound","detail":"Not found"}`

	@(private = "file")
	FAKE_LIMIT :: `{"error":"NotPermitted","detail":"License key activation limit already reached"}`

	@(private = "file")
	FAKE_BUSY :: `{"error":"TooManyRequests","detail":"Rate limit exceeded"}`

	@(private = "file")
	polar_fake :: proc(scenario, action: string) -> (status: int, response: []u8, ok: bool) {
		reply :: proc(status: int, body: string) -> (int, []u8, bool) {
			return status, transmute([]u8)body, true
		}

		switch scenario {
		case "offline":
			return 0, nil, false
		case "busy":
			return reply(429, FAKE_BUSY)
		case "wrong-key", "ended":
			return reply(404, FAKE_NOT_FOUND)
		case "full":
			if action == "activate" do return reply(403, FAKE_LIMIT)
		}

		switch action {
		case "activate":
			return reply(200, FAKE_ACTIVATION)
		case "validate":
			return reply(200, FAKE_VALIDATED)
		}
		return reply(204, "")
	}
}
