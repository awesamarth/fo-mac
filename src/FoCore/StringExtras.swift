extension String {
    var nonEmptyString: String? { isEmpty ? nil : self }
}
