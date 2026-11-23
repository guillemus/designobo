start
page=$(project Fz)
frame "$page" A >/dev/null
b=$(frame "$page" B)
open_project Fz
steps "select:$b-0" idle click:@X key:cmd+a type:nan key:enter idle fit idle >/dev/null
state=$(steps state)
listed=$(cli ls Fz)
for bad in NaN Inf; do
	expect_not "$state" $bad "the app shows $bad after typing nan in X"
	expect_not "$listed" $bad "the database holds $bad after typing nan in X"
done
