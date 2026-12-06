#+test
package db

import "base:runtime"
import "core:fmt"
import "core:reflect"
import "core:testing"
import "libs:dsql"

@(private = "file")
Column :: struct {
	name:    string,
	type:    string,
	notnull: bool,
	pk:      i64,
}

@(test)
test_schema_odin_matches_schema_sql :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	tables_query :: `
		SELECT name
		FROM sqlite_schema
		WHERE type = 'table' AND name NOT LIKE 'sqlite_%'
		ORDER BY name`
	columns_query :: `
		SELECT name, type, "notnull", pk
		FROM pragma_table_info(?)
		ORDER BY cid`

	tables := make([dynamic]string, context.temp_allocator)
	testing.expect_value(t, dsql.select(conn, &tables, tables_query), Error.None)
	testing.expect_value(t, len(tables), len(schema_rows))

	for table in tables {
		row, found := schema_row(table)
		if !testing.expectf(t, found, "table %s has no struct in schema.odin", table) do continue

		columns := make([dynamic]Column, context.temp_allocator)
		testing.expect_value(t, dsql.select(conn, &columns, columns_query, table), Error.None)

		fields := reflect.struct_fields_zipped(row)
		if len(fields) != len(columns) {
			testing.expectf(
				t,
				false,
				"%v has %d fields, %s has %d columns",
				row,
				len(fields),
				table,
				len(columns),
			)
			continue
		}

		for column, i in columns {
			field := fields[i]
			label := fmt.tprintf("%v.%s", row, field.name)
			testing.expectf(t, field.name == column.name, "%s is column %s", label, column.name)

			// An INTEGER PRIMARY KEY is the rowid, never NULL, though table_info doesn't say so.
			nullable := !column.notnull && column.pk == 0
			value_type, is_maybe := maybe_value(field.type)
			testing.expectf(t, is_maybe == nullable, "%s: Maybe only for a nullable column", label)
			testing.expectf(
				t,
				type_fits(value_type, column.type),
				"%s is a %v, column %s is %s",
				label,
				field.type.id,
				column.name,
				column.type,
			)
		}
	}
}

@(private = "file")
schema_row :: proc(table: string) -> (typeid, bool) {
	for entry in schema_rows {
		if entry.table == table do return entry.row, true
	}

	return nil, false
}

// The T of a Maybe(T), else the type itself.
@(private = "file")
maybe_value :: proc(type: ^runtime.Type_Info) -> (^runtime.Type_Info, bool) {
	info, is_union := runtime.type_info_base(type).variant.(runtime.Type_Info_Union)
	if !is_union || len(info.variants) != 1 do return type, false

	return info.variants[0], true
}

@(private = "file")
type_fits :: proc(type: ^runtime.Type_Info, column_type: string) -> bool {
	base := runtime.type_info_base(type)
	#partial switch info in base.variant {
	case runtime.Type_Info_Integer, runtime.Type_Info_Boolean:
		return column_type == "INTEGER"
	case runtime.Type_Info_Float:
		return column_type == "REAL"
	case runtime.Type_Info_String:
		return column_type == "TEXT"
	case runtime.Type_Info_Slice:
		return column_type == "BLOB" && info.elem.id == u8
	}

	return false
}
