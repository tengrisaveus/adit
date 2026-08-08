dict_record: dict_record.m
	clang -fobjc-arc dict_record.m -framework Foundation -framework CoreServices -o dict_record

clean:
	rm -f dict_record

.PHONY: clean
